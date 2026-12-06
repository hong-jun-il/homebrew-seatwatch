// Package budgetalert 는 GCP 예산 알림(Pub/Sub)을 받아 디스코드 웹후크로 보내는 Cloud Run 함수다.
//
// 예산 → Pub/Sub 토픽(budget-alerts) → 이 함수 → DISCORD_WEBHOOK_URL
//
// 예산 알림은 하루에도 여러 번 같은 내용으로 오기 때문에, 비용 기간(달)마다 넘은 문턱을
// GCS 객체(STATE_BUCKET/budget-alert/<기간>.txt)에 적어 두고, 새 문턱을 넘었을 때만 디스코드로 보낸다.
package budgetalert

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"cloud.google.com/go/storage"
	"github.com/GoogleCloudPlatform/functions-framework-go/functions"
	"github.com/cloudevents/sdk-go/v2/event"
)

func init() {
	functions.CloudEvent("BudgetAlert", budgetAlert)
}

// Pub/Sub 이벤트의 모양
type pubsubData struct {
	Message struct {
		Data []byte `json:"data"`
	} `json:"message"`
}

// 예산 알림 본문 (https://cloud.google.com/billing/docs/how-to/budgets-programmatic-notifications)
type budgetNotification struct {
	BudgetDisplayName      string   `json:"budgetDisplayName"`
	AlertThresholdExceeded *float64 `json:"alertThresholdExceeded"`
	CostAmount             float64  `json:"costAmount"`
	BudgetAmount           float64  `json:"budgetAmount"`
	CurrencyCode           string   `json:"currencyCode"`
	CostIntervalStart      string   `json:"costIntervalStart"`
}

func budgetAlert(ctx context.Context, e event.Event) error {
	var d pubsubData
	if err := json.Unmarshal(e.Data(), &d); err != nil {
		return fmt.Errorf("pubsub 이벤트 해석 실패: %w", err)
	}
	var n budgetNotification
	if err := json.Unmarshal(d.Message.Data, &n); err != nil {
		return fmt.Errorf("예산 알림 해석 실패: %w", err)
	}
	if n.AlertThresholdExceeded == nil {
		return nil // 아직 어떤 문턱도 넘지 않음: 보낼 것 없음
	}
	th := *n.AlertThresholdExceeded

	period := n.CostIntervalStart
	if t, err := time.Parse(time.RFC3339, period); err == nil {
		period = t.Format("2006-01")
	}
	isNew, save, err := newThreshold(ctx, period, th)
	if err != nil {
		// 기록을 못 읽으면 중복을 감수하고 보낸다 (알림을 놓치는 것보다 낫다)
		fmt.Fprintln(os.Stderr, "문턱 기록 읽기 실패:", err)
		isNew = true
	}
	if !isNew {
		return nil
	}

	msg := fmt.Sprintf("⚠️ GCP 비용 알림 · %s\n%s 기간 사용액 %s / 예산 %s (%.0f%% 문턱 넘음)\n무료 등급을 벗어난 자원이 있는지 확인하세요: https://console.cloud.google.com/billing",
		n.BudgetDisplayName, period, money(n.CostAmount, n.CurrencyCode), money(n.BudgetAmount, n.CurrencyCode), th*100)
	if err := postDiscord(ctx, msg); err != nil {
		return err // 실패하면 Pub/Sub 가 다시 보낸다
	}
	if save != nil {
		if err := save(); err != nil {
			fmt.Fprintln(os.Stderr, "문턱 기록 저장 실패:", err)
		}
	}
	return nil
}

func money(v float64, cur string) string {
	if cur == "KRW" || cur == "JPY" {
		return fmt.Sprintf("%.0f %s", v, cur)
	}
	return fmt.Sprintf("%.2f %s", v, cur)
}

// newThreshold 는 이번 기간에 처음 넘은 (더 높은) 문턱인지 본다. save 를 부르면 기록한다.
func newThreshold(ctx context.Context, period string, th float64) (bool, func() error, error) {
	bucket := os.Getenv("STATE_BUCKET")
	if bucket == "" {
		return true, nil, nil // 기록 없이 쓰면 매번 보낸다
	}
	client, err := storage.NewClient(ctx)
	if err != nil {
		return true, nil, err
	}
	obj := client.Bucket(bucket).Object("budget-alert/" + period + ".txt")
	last := -1.0
	if r, err := obj.NewReader(ctx); err == nil {
		b, _ := io.ReadAll(r)
		_ = r.Close() // 다 읽었으니 닫기 실패는 상관없다
		if v, err := strconv.ParseFloat(strings.TrimSpace(string(b)), 64); err == nil {
			last = v
		}
	} else if !errors.Is(err, storage.ErrObjectNotExist) {
		return true, nil, err
	}
	if th <= last {
		return false, nil, nil
	}
	save := func() error {
		w := obj.NewWriter(ctx)
		if _, err := w.Write([]byte(strconv.FormatFloat(th, 'f', -1, 64))); err != nil {
			_ = w.Close() // 쓰기 오류를 돌려주는 게 우선
			return err
		}
		return w.Close()
	}
	return true, save, nil
}

func postDiscord(ctx context.Context, content string) error {
	hook := os.Getenv("DISCORD_WEBHOOK_URL")
	if hook == "" {
		return errors.New("DISCORD_WEBHOOK_URL 이 없습니다")
	}
	body, _ := json.Marshal(map[string]any{
		"username":         "Seatwatch",
		"content":          content,
		"allowed_mentions": map[string]any{"parse": []string{}},
	})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, hook, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := (&http.Client{Timeout: 10 * time.Second}).Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("디스코드 HTTP %d", resp.StatusCode)
	}
	return nil
}
