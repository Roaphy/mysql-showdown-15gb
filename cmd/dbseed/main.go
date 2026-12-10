// dbseed writes the stress-test dataset as TSV files for LOAD DATA.
//
// It is much faster than row-by-row INSERT: the SQL seeder in sql/02-seed.sql
// is fine for a few hundred thousand rows, this tool is for 15 GB and up.
//
//	dbseed -dir /var/tmp/csv -logs 20000000
//
// Then load it with sql/load-data.sh.
package main

import (
	"bufio"
	"flag"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"strconv"
	"time"
)

type tsv struct {
	f     *os.File
	w     *bufio.Writer
	buf   []byte
	first bool
}

func newTSV(path string) (*tsv, error) {
	f, err := os.Create(path)
	if err != nil {
		return nil, err
	}
	return &tsv{f: f, w: bufio.NewWriterSize(f, 1<<20), first: true}, nil
}

func (t *tsv) str(s string) {
	if !t.first {
		t.buf = append(t.buf, '\t')
	}
	t.first = false
	t.buf = append(t.buf, s...)
}

func (t *tsv) num(i int64) {
	if !t.first {
		t.buf = append(t.buf, '\t')
	}
	t.first = false
	t.buf = strconv.AppendInt(t.buf, i, 10)
}

func (t *tsv) flt(f float64, prec int) {
	if !t.first {
		t.buf = append(t.buf, '\t')
	}
	t.first = false
	t.buf = strconv.AppendFloat(t.buf, f, 'f', prec, 64)
}

func (t *tsv) end() {
	t.buf = append(t.buf, '\n')
	if _, err := t.w.Write(t.buf); err != nil {
		panic(err)
	}
	t.buf = t.buf[:0]
	t.first = true
}

func (t *tsv) close() {
	t.w.Flush()
	t.f.Close()
}

var (
	levels   = []string{"DEBUG", "INFO", "INFO", "WARN", "ERROR"}
	services = []string{"api", "checkout", "worker", "auth"}
	statuses = []string{"new", "open", "pending", "closed"}
	paystate = []string{"pending", "authorized", "captured", "refunded", "failed"}
	curr     = []string{"EUR", "USD", "GBP"}
	networks = []string{"visa", "mastercard", "amex", "discover"}
	segments = []string{"retail", "smb", "enterprise"}
	countries = []string{"DE", "FR", "US", "GB", "AE"}
	cats     = []string{"hardware", "software", "service", "license", "training", "support"}
	subjects = []string{"Login", "Billing", "Export", "API", "Refund", "Setup"}
)

func pick(r *rand.Rand, v []string) string { return v[r.Intn(len(v))] }

func main() {
	dir := flag.String("dir", "/var/tmp/csv", "output directory")
	nTickets := flag.Int("tickets", 2000000, "tickets")
	nEvents := flag.Int("events", 8000000, "ticket events")
	nPay := flag.Int("payments", 3000000, "payments")
	nLedger := flag.Int("ledger", 8000000, "ledger rows")
	nLogs := flag.Int("logs", 20000000, "log lines")
	nFacts := flag.Int("facts", 12000000, "fact rows")
	nCust := flag.Int("customers", 1000000, "customers")
	nProd := flag.Int("products", 200000, "products")
	flag.Parse()

	if err := os.MkdirAll(*dir, 0o755); err != nil {
		panic(err)
	}
	r := rand.New(rand.NewSource(20261209))
	now := time.Now().UTC()
	start := time.Now()

	writeTickets(filepath.Join(*dir, "tickets.tsv"), r, *nTickets, now)
	writeEvents(filepath.Join(*dir, "events.tsv"), r, *nTickets, *nEvents, now)
	writePayments(filepath.Join(*dir, "payments.tsv"), r, *nPay, now)
	writeLedger(filepath.Join(*dir, "ledger.tsv"), r, *nPay, *nLedger, now)
	writeLogs(filepath.Join(*dir, "logs.tsv"), r, *nLogs, now)
	writeCustomers(filepath.Join(*dir, "customers.tsv"), r, *nCust, now)
	writeProducts(filepath.Join(*dir, "products.tsv"), r, *nProd)
	writeFacts(filepath.Join(*dir, "facts.tsv"), r, *nCust, *nProd, *nFacts, now)

	var total int64
	entries, _ := os.ReadDir(*dir)
	for _, e := range entries {
		if info, err := e.Info(); err == nil {
			total += info.Size()
			fmt.Printf("%-16s %8.2f GB\n", e.Name(), float64(info.Size())/(1<<30))
		}
	}
	fmt.Printf("total %.2f GB in %s\n", float64(total)/(1<<30), time.Since(start).Truncate(time.Second))
}

func writeTickets(path string, r *rand.Rand, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	for i := 0; i < n; i++ {
		ts := now.Add(-time.Duration(r.Intn(365*24)) * time.Hour).Format("2006-01-02 15:04:05")
		t.str(fmt.Sprintf("%s issue #%d", pick(r, subjects), i))
		t.str(fmt.Sprintf("Reported by user %d: %s", 1+r.Intn(1000000), "the page does not respond"))
		t.str(pick(r, statuses))
		t.num(int64(1 + r.Intn(4)))
		t.num(int64(1 + r.Intn(1000000)))
		t.num(int64(1 + r.Intn(200)))
		switch r.Intn(3) {
		case 0:
			t.str(`{"source":"web","tags":["eu","vip"]}`)
		case 1:
			t.str(`{"source":"email","tags":["eu","basic"]}`)
		default:
			t.str(`{"source":"phone","tags":["us","basic"]}`)
		}
		t.str(ts)
		t.end()
	}
}

func writeEvents(path string, r *rand.Rand, tickets, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	kinds := []string{"comment", "status", "assign", "sla"}
	for i := 0; i < n; i++ {
		t.num(int64(1 + r.Intn(tickets)))
		t.num(int64(1 + r.Intn(200)))
		t.str(pick(r, kinds))
		t.str(fmt.Sprintf("event %d: agent replied to the customer", i))
		t.str(now.Add(-time.Duration(r.Intn(180*24)) * time.Hour).Format("2006-01-02 15:04:05"))
		t.end()
	}
}

func payload(r *rand.Rand) string {
	return fmt.Sprintf(`{"method":"card","card":{"network":%q,"last4":"%04d","auth":{"cvv_checked":true,"3ds":"%s"}},"splits":[{"currency":%q,"amount":12.50},{"currency":"USD","amount":3.25}],"tags":["eu","%s"],"metadata":{"ip":"10.0.%d.%d","attempt":%d}}`,
		pick(r, networks), r.Intn(10000), pick(r, []string{"y", "n"}), pick(r, curr),
		pick(r, []string{"retry", "first"}), r.Intn(50), 1+r.Intn(250), 1+r.Intn(3))
}

func writePayments(path string, r *rand.Rand, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	for i := 0; i < n; i++ {
		t.str(fmt.Sprintf("00000000-0000-4000-8000-%012d", i))
		t.num(int64(1 + r.Intn(1000000)))
		t.flt(float64(1+r.Intn(500000))/100, 4)
		t.str(pick(r, curr))
		t.str(pick(r, paystate))
		t.str(payload(r))
		t.str(now.Add(-time.Duration(r.Intn(365*24)) * time.Hour).Format("2006-01-02 15:04:05"))
		t.end()
	}
}

func writeLedger(path string, r *rand.Rand, payments, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	for i := 0; i < n; i++ {
		t.num(int64(1 + r.Intn(payments)))
		if r.Intn(2) == 0 {
			t.str("debit")
		} else {
			t.str("credit")
		}
		t.flt(float64(1+r.Intn(500000))/100, 4)
		t.str(now.Add(-time.Duration(r.Intn(365*24)) * time.Hour).Format("2006-01-02 15:04:05"))
		t.end()
	}
}

func writeLogs(path string, r *rand.Rand, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	paths := []string{"/pay", "/tickets", "/export", "/login"}
	const hex = "0123456789abcdef"
	trace := make([]byte, 32)
	for i := 0; i < n; i++ {
		for j := range trace {
			trace[j] = hex[r.Intn(16)]
		}
		t.str(now.Add(-time.Duration(r.Intn(43200)) * time.Minute).Format("2006-01-02 15:04:05.000"))
		t.str(pick(r, levels))
		t.str(pick(r, services))
		t.str(string(trace))
		t.str(fmt.Sprintf("request %d finished in %d ms", i, r.Intn(900)))
		t.str(fmt.Sprintf(`{"path":%q,"status":%d,"ms":%d}`, pick(r, paths),
			200+(r.Intn(2)*300), r.Intn(900)))
		t.end()
	}
}

func writeCustomers(path string, r *rand.Rand, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	for i := 1; i <= n; i++ {
		t.num(int64(i))
		t.str(fmt.Sprintf("Customer %d", i))
		t.str(pick(r, segments))
		t.str(pick(r, countries))
		t.str(now.AddDate(0, 0, -r.Intn(1500)).Format("2006-01-02"))
		t.end()
	}
}

func writeProducts(path string, r *rand.Rand, n int) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	for i := 1; i <= n; i++ {
		t.num(int64(i))
		t.str(fmt.Sprintf("SKU-%06d", i))
		t.str(fmt.Sprintf("Product %d", i))
		t.str(pick(r, cats))
		t.flt(10+float64(r.Intn(99000))/100, 2)
		t.end()
	}
}

func writeFacts(path string, r *rand.Rand, customers, products, n int, now time.Time) {
	t, err := newTSV(path)
	if err != nil {
		panic(err)
	}
	defer t.close()
	base := time.Date(2024, 1, 1, 0, 0, 0, 0, time.UTC)
	for i := 0; i < n; i++ {
		d := base.AddDate(0, 0, r.Intn(1095))
		t.num(int64(d.Year()*10000 + int(d.Month())*100 + d.Day()))
		t.num(int64(1 + r.Intn(customers)))
		t.num(int64(1 + r.Intn(products)))
		t.num(int64(1 + r.Intn(8)))
		t.num(int64(1 + r.Intn(5)))
		t.flt(10+float64(r.Intn(200000))/100, 2)
		t.flt(float64(r.Intn(2000))/100, 2)
		t.flt(5+float64(r.Intn(150000))/100, 2)
		t.str(now.Add(-time.Duration(r.Intn(700*24)) * time.Hour).Format("2006-01-02 15:04:05"))
		t.end()
	}
}
