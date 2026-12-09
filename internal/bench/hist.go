package bench

import (
	"math"
	"sort"
	"sync"
	"time"
)

// maxSamples caps the memory used per operation. Percentiles are computed
// from a first-come sample, which is enough for a load test.
const maxSamples = 200000

type hist struct {
	mu         sync.Mutex
	us         []int64
	count      int64
	errs       int64
	errSamples map[string]int64
}

func newHist() *hist {
	return &hist{errSamples: map[string]int64{}}
}

func (h *hist) record(d time.Duration, err error) {
	us := d.Microseconds()
	h.mu.Lock()
	h.count++
	if err != nil {
		h.errs++
		h.errSamples[errKey(err)]++
	}
	if len(h.us) < maxSamples {
		h.us = append(h.us, us)
	}
	h.mu.Unlock()
}

func (h *hist) summary(name string, elapsed time.Duration) (OpResult, map[string]int64) {
	h.mu.Lock()
	count, errs := h.count, h.errs
	samples := append([]int64(nil), h.us...)
	errsOut := make(map[string]int64, len(h.errSamples))
	for k, v := range h.errSamples {
		errsOut[k] = v
	}
	h.mu.Unlock()

	out := OpResult{Name: name, Count: count, Errors: errs}
	if elapsed > 0 {
		out.OpsPerSec = float64(count) / elapsed.Seconds()
	}
	if len(samples) > 0 {
		sort.Slice(samples, func(i, j int) bool { return samples[i] < samples[j] })
		out.P50ms = toMs(percentile(samples, 0.50))
		out.P95ms = toMs(percentile(samples, 0.95))
		out.P99ms = toMs(percentile(samples, 0.99))
		out.MaxMs = toMs(float64(samples[len(samples)-1]))
	}
	return out, errsOut
}

func percentile(sorted []int64, p float64) float64 {
	if len(sorted) == 0 {
		return 0
	}
	i := int(float64(len(sorted)-1) * p)
	return float64(sorted[i])
}

func toMs(us float64) float64 {
	return math.Round(us/10) / 100
}
