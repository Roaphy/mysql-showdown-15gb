// Package bench runs a workload against MySQL and reports latency and errors.
package bench

import (
	"context"
	"database/sql"
	"math/rand"
	"strings"
	"sync"
	"time"
)

// Op is one operation a worker can run.
type Op struct {
	Name   string
	Weight int
	Fn     func(ctx context.Context, db *sql.DB) error
}

// Workload is a named list of weighted operations.
type Workload struct {
	Name string
	Ops  []Op
}

func (w Workload) pick(r *rand.Rand) int {
	total := 0
	for _, o := range w.Ops {
		total += o.Weight
	}
	if total <= 0 {
		return 0
	}
	n := r.Intn(total)
	for i, o := range w.Ops {
		if n < o.Weight {
			return i
		}
		n -= o.Weight
	}
	return len(w.Ops) - 1
}

// Runner drives a workload with N workers until the context ends.
type Runner struct {
	Workers   int
	Think     time.Duration
	OpTimeout time.Duration
	Work      Workload
}

// OpResult is the summary of one operation.
type OpResult struct {
	Name      string  `json:"name"`
	Count     int64   `json:"count"`
	Errors    int64   `json:"errors"`
	OpsPerSec float64 `json:"ops_per_second"`
	P50ms     float64 `json:"p50_ms"`
	P95ms     float64 `json:"p95_ms"`
	P99ms     float64 `json:"p99_ms"`
	MaxMs     float64 `json:"max_ms"`
}

// Result is the summary of one run.
type Result struct {
	Scenario     string           `json:"scenario"`
	Workers      int              `json:"workers"`
	DurationSec  float64          `json:"duration_seconds"`
	TotalOps     int64            `json:"total_ops"`
	TotalErrors  int64            `json:"total_errors"`
	OpsPerSec    float64          `json:"ops_per_second"`
	Ops          []OpResult       `json:"ops"`
	ErrorSamples map[string]int64 `json:"error_samples,omitempty"`
}

// Run starts the workers and blocks until ctx is done.
func (r Runner) Run(ctx context.Context, db *sql.DB) Result {
	start := time.Now()
	hists := make([]*hist, len(r.Work.Ops))
	for i := range hists {
		hists[i] = newHist()
	}
	timeout := r.OpTimeout
	if timeout <= 0 {
		timeout = 2 * time.Minute
	}

	var wg sync.WaitGroup
	for w := 0; w < r.Workers; w++ {
		wg.Add(1)
		go func(w int) {
			defer wg.Done()
			rnd := rand.New(rand.NewSource(start.UnixNano() + int64(w)*7919))
			for ctx.Err() == nil {
				i := r.Work.pick(rnd)
				opCtx, cancel := context.WithTimeout(context.Background(), timeout)
				t0 := time.Now()
				err := r.Work.Ops[i].Fn(opCtx, db)
				cancel()
				hists[i].record(time.Since(t0), err)
				if r.Think > 0 {
					time.Sleep(time.Duration(rnd.Int63n(int64(r.Think) + 1)))
				}
			}
		}(w)
	}
	wg.Wait()
	elapsed := time.Since(start)

	res := Result{
		Scenario:     r.Work.Name,
		Workers:      r.Workers,
		DurationSec:  elapsed.Seconds(),
		ErrorSamples: map[string]int64{},
	}
	for i, h := range hists {
		or, errs := h.summary(r.Work.Ops[i].Name, elapsed)
		res.Ops = append(res.Ops, or)
		res.TotalOps += or.Count
		res.TotalErrors += or.Errors
		for k, v := range errs {
			res.ErrorSamples[k] += v
		}
	}
	if res.ErrorSamples != nil && len(res.ErrorSamples) == 0 {
		res.ErrorSamples = nil
	}
	if res.DurationSec > 0 {
		res.OpsPerSec = float64(res.TotalOps) / res.DurationSec
	}
	return res
}

func errKey(err error) string {
	s := strings.ReplaceAll(err.Error(), "\n", " ")
	if len(s) > 140 {
		s = s[:140]
	}
	return s
}
