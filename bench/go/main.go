// The connect-go side of the benchmarks (see ../README section in grpc's
// README.md):
//
//	go run . server [-port 27600] [-tuned]   a connect-go Shop.Put server
//	go run . load -url http://localhost:27600 [-json] [-h2] [-protocol connect|grpc|grpcweb] [-c 16] [-d 10s]
//
// load calls Shop.Put from -c goroutines for -d and prints
// "calls/s p50_us p99_us".
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net/http"
	"os"
	"runtime/debug"
	"sort"
	"sync"
	"time"

	"bench/shopv1"

	"connectrpc.com/connect"
)

const put = "/shop.v1.Shop/Put"

func main() {
	if len(os.Args) < 2 {
		log.Fatal("usage: bench server|load [flags]")
	}
	switch os.Args[1] {
	case "server":
		server(os.Args[2:])
	case "load":
		load(os.Args[2:])
	default:
		log.Fatalf("unknown command %q", os.Args[1])
	}
}

// ---------------------------------------------------------------- server

func server(args []string) {
	fs := flag.NewFlagSet("server", flag.ExitOnError)
	port := fs.Int("port", 27600, "port")
	tuned := fs.Bool("tuned", false, "GOGC=400 and a 64 KB read buffer")
	fs.Parse(args)
	if *tuned {
		debug.SetGCPercent(400)
	}
	h := connect.NewUnaryHandler(put, func(_ context.Context, r *connect.Request[shopv1.Ask]) (*connect.Response[shopv1.Got], error) {
		return connect.NewResponse(&shopv1.Got{City: r.Msg.City, Cents: r.Msg.Cents, Seen: []string{"connect"}}), nil
	})
	mux := http.NewServeMux()
	mux.Handle(put, h)
	p := new(http.Protocols)
	p.SetHTTP1(true)
	p.SetUnencryptedHTTP2(true)
	s := &http.Server{Addr: fmt.Sprintf(":%d", *port), Handler: mux, Protocols: p}
	if *tuned {
		s.HTTP2 = &http.HTTP2Config{MaxReadFrameSize: 1 << 16}
	}
	log.Fatal(s.ListenAndServe())
}

// ---------------------------------------------------------------- load

func load(args []string) {
	fs := flag.NewFlagSet("load", flag.ExitOnError)
	url := fs.String("url", "http://localhost:27600", "server")
	json := fs.Bool("json", false, "JSON instead of binary proto")
	h2 := fs.Bool("h2", false, "HTTP/2 (h2c) instead of HTTP/1.1")
	protocol := fs.String("protocol", "connect", "connect, grpc or grpcweb")
	workers := fs.Int("c", 16, "concurrent callers")
	length := fs.Duration("d", 10*time.Second, "how long")
	fs.Parse(args)

	t := &http.Transport{MaxIdleConnsPerHost: *workers, MaxConnsPerHost: 0}
	if *h2 {
		p := new(http.Protocols)
		p.SetUnencryptedHTTP2(true)
		t.Protocols = p
	}
	var opts []connect.ClientOption
	if *json {
		opts = append(opts, connect.WithProtoJSON())
	}
	switch *protocol {
	case "grpc":
		opts = append(opts, connect.WithGRPC())
	case "grpcweb":
		opts = append(opts, connect.WithGRPCWeb())
	}
	c := connect.NewClient[shopv1.Ask, shopv1.Got](&http.Client{Transport: t}, *url+put, opts...)

	ask := &shopv1.Ask{City: "Montreal", Cents: 1437}
	end := time.Now().Add(*length)
	var mu sync.Mutex
	var all []time.Duration
	var wg sync.WaitGroup
	for range *workers {
		wg.Add(1)
		go func() {
			defer wg.Done()
			var mine []time.Duration
			for time.Now().Before(end) {
				start := time.Now()
				if _, err := c.CallUnary(context.Background(), connect.NewRequest(ask)); err != nil {
					log.Fatal(err)
				}
				mine = append(mine, time.Since(start))
			}
			mu.Lock()
			all = append(all, mine...)
			mu.Unlock()
		}()
	}
	wg.Wait()
	sort.Slice(all, func(i, j int) bool { return all[i] < all[j] })
	fmt.Printf("%.0f %d %d\n", float64(len(all))/length.Seconds(),
		all[len(all)/2].Microseconds(), all[len(all)*99/100].Microseconds())
}
