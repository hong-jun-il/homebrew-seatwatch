package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"

	"github.com/oracle/oci-go-sdk/v65/common"
	"github.com/oracle/oci-go-sdk/v65/core"
	"github.com/oracle/oci-go-sdk/v65/identity"
)

// Cloud 는 엔진이 클라우드에 하는 일. 진짜 OCI(ociCloud)와 --mock(mockCloud) 두 구현이 있다.
// 간격 조절·오류 분류·성공 처리 같은 엔진 로직은 어느 쪽이든 그대로 거친다.
type Cloud interface {
	// Setup 은 e.tenancy·e.region·e.ads·e.cfg.SubnetID·e.sshUser 와 작업별 ImageID 를 채운다.
	Setup(ctx context.Context, e *Engine) error
	Launch(ctx context.Context, e *Engine, j *Job, ad string) (id string, err error)
	FindExisting(ctx context.Context, e *Engine, j *Job) (id string)
	// Describe 는 생성 시각(RFC3339)·RUNNING 여부·공인 IP 를 돌려준다. 모르면 빈 값.
	Describe(ctx context.Context, e *Engine, id string) (created string, running bool, ip string)
}

// ociCloud 는 OCI Go SDK 로 실제 계정에 요청한다.
type ociCloud struct {
	compute core.ComputeClient
	vnet    core.VirtualNetworkClient
	ident   identity.IdentityClient
}

// Setup 은 클라이언트와 공용 자원(가용 도메인·서브넷)·작업별 이미지를 찾는다. 실패하면 이유를 돌려준다.
func (c *ociCloud) Setup(ctx context.Context, e *Engine) error {
	p, err := e.provider()
	if err != nil {
		return err
	}
	if e.tenancy, err = p.TenancyOCID(); err != nil || e.tenancy == "" {
		if e.cfg.TenancyID == "" {
			return fmt.Errorf("테넌시 ID를 알 수 없습니다: %v", err)
		}
		e.tenancy = e.cfg.TenancyID
	}
	if e.region, err = p.Region(); err != nil {
		return fmt.Errorf("지역을 알 수 없습니다: %v", err)
	}
	if e.cfg.CompartmentID == "" {
		e.cfg.CompartmentID = e.tenancy
	}
	if c.compute, err = core.NewComputeClientWithConfigurationProvider(p); err != nil {
		return fmt.Errorf("컴퓨트 클라이언트: %v", err)
	}
	if c.vnet, err = core.NewVirtualNetworkClientWithConfigurationProvider(p); err != nil {
		return fmt.Errorf("네트워크 클라이언트: %v", err)
	}
	if c.ident, err = identity.NewIdentityClientWithConfigurationProvider(p); err != nil {
		return fmt.Errorf("IAM 클라이언트: %v", err)
	}

	adResp, err := c.ident.ListAvailabilityDomains(ctx, identity.ListAvailabilityDomainsRequest{CompartmentId: &e.tenancy})
	if err != nil || len(adResp.Items) == 0 {
		return fmt.Errorf("가용 도메인 목록을 못 가져왔습니다. %s", e.hint)
	}
	e.ads = e.ads[:0]
	for _, ad := range adResp.Items {
		e.ads = append(e.ads, *ad.Name)
	}

	if e.cfg.SubnetID == "" {
		sr, err := c.vnet.ListSubnets(ctx, core.ListSubnetsRequest{CompartmentId: &e.cfg.CompartmentID})
		if err != nil {
			return fmt.Errorf("서브넷 목록을 못 가져왔습니다: %v", err)
		}
		for _, s := range sr.Items {
			if s.LifecycleState == core.SubnetLifecycleStateAvailable && s.ProhibitPublicIpOnVnic != nil && !*s.ProhibitPublicIpOnVnic {
				e.cfg.SubnetID = *s.Id
				break
			}
		}
		if e.cfg.SubnetID == "" {
			return errors.New("공인 서브넷이 없습니다. 콘솔 > Networking > VCN > 'Start VCN Wizard' (인터넷 연결 포함)로 먼저 만드세요")
		}
	}

	e.sshUser = map[string]string{}
	for _, j := range e.jobs {
		if j.ImageID == "" {
			id, err := c.findImage(ctx, e, j)
			if err != nil {
				return err
			}
			j.ImageID = id
		}
		e.sshUser[j.ID] = "ubuntu"
		if strings.Contains(j.OSName, "Oracle") {
			e.sshUser[j.ID] = "opc"
		}
	}
	return nil
}

// findImage 는 작업의 OS·셰이프에 맞는 최신 이미지를 고른다.
// OS_VERSION 에 "Minimal" 이 있으면 Minimal 이미지를 그대로 쓰고, 아니면 Minimal 은 뺀다.
func (c *ociCloud) findImage(ctx context.Context, e *Engine, j *Job) (string, error) {
	ir, err := c.compute.ListImages(ctx, core.ListImagesRequest{
		CompartmentId:          &e.cfg.CompartmentID,
		OperatingSystem:        &j.OSName,
		OperatingSystemVersion: &j.OSVersion,
		Shape:                  &j.Shape,
		SortBy:                 core.ListImagesSortByTimecreated,
		SortOrder:              core.ListImagesSortOrderDesc,
	})
	if err != nil {
		return "", fmt.Errorf("이미지 목록을 못 가져왔습니다: %v", err)
	}
	wantMinimal := strings.Contains(j.OSVersion, "Minimal")
	for _, img := range ir.Items {
		if img.DisplayName == nil {
			continue
		}
		if wantMinimal || !strings.Contains(*img.DisplayName, "Minimal") {
			return *img.Id, nil
		}
	}
	return "", fmt.Errorf("%s %s (%s) 이미지를 못 찾았습니다. OS_VERSION 이나 IMAGE_ID 를 지정하세요", j.OSName, j.OSVersion, j.Shape)
}

// FindExisting 은 같은 이름으로 이미 만들어 둔(지워지지 않은) 인스턴스를 찾는다.
func (c *ociCloud) FindExisting(ctx context.Context, e *Engine, j *Job) string {
	r, err := c.compute.ListInstances(ctx, core.ListInstancesRequest{
		CompartmentId: &e.cfg.CompartmentID,
		DisplayName:   &j.DisplayName,
	})
	if err != nil {
		return ""
	}
	for _, in := range r.Items {
		if in.LifecycleState != core.InstanceLifecycleStateTerminating && in.LifecycleState != core.InstanceLifecycleStateTerminated {
			return *in.Id
		}
	}
	return ""
}

// Launch 는 인스턴스 생성 요청 1건. SDK 자체 재시도는 끈다.
func (c *ociCloud) Launch(ctx context.Context, e *Engine, j *Job, ad string) (string, error) {
	key, err := os.ReadFile(e.cfg.SSH)
	if err != nil {
		e.die("SSH 공개키를 읽지 못했습니다: %s", e.cfg.SSH)
	}
	details := core.LaunchInstanceDetails{
		AvailabilityDomain: &ad,
		CompartmentId:      &e.cfg.CompartmentID,
		Shape:              &j.Shape,
		DisplayName:        &j.DisplayName,
		SourceDetails:      core.InstanceSourceViaImageDetails{ImageId: &j.ImageID, BootVolumeSizeInGBs: &j.BootGB},
		CreateVnicDetails:  &core.CreateVnicDetails{SubnetId: &e.cfg.SubnetID, AssignPublicIp: ptr(true)},
		Metadata:           map[string]string{"ssh_authorized_keys": strings.TrimSpace(string(key))},
	}
	if j.flex() { // 고정 셰이프(E2.1.Micro 등)에 ShapeConfig 를 넣으면 오류가 난다
		details.ShapeConfig = &core.LaunchInstanceShapeConfigDetails{Ocpus: &j.OCPUs, MemoryInGBs: &j.MemoryGB}
	}
	noRetry := common.NoRetryPolicy() // SDK 자체 재시도 끔: 간격은 pacer 가 관리한다
	r, err := c.compute.LaunchInstance(ctx, core.LaunchInstanceRequest{
		LaunchInstanceDetails: details,
		RequestMetadata:       common.RequestMetadata{RetryPolicy: &noRetry},
	})
	if err != nil {
		return "", err
	}
	return *r.Id, nil
}

// Describe 는 인스턴스 상태와 공인 IP 를 조회한다.
func (c *ociCloud) Describe(ctx context.Context, e *Engine, id string) (created string, running bool, ip string) {
	r, err := c.compute.GetInstance(ctx, core.GetInstanceRequest{InstanceId: &id})
	if err != nil {
		return "", false, ""
	}
	if r.TimeCreated != nil {
		created = r.TimeCreated.Format(time.RFC3339)
	}
	running = r.LifecycleState == core.InstanceLifecycleStateRunning
	if va, err := c.compute.ListVnicAttachments(ctx, core.ListVnicAttachmentsRequest{CompartmentId: &e.cfg.CompartmentID, InstanceId: &id}); err == nil && len(va.Items) > 0 && va.Items[0].VnicId != nil {
		if v, err := c.vnet.GetVnic(ctx, core.GetVnicRequest{VnicId: va.Items[0].VnicId}); err == nil && v.PublicIp != nil {
			ip = *v.PublicIp
		}
	}
	return created, running, ip
}
