// SPDX-License-Identifier: MIT
package main

import (
	"context"
	"crypto/subtle"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"time"

	"golang.org/x/oauth2"
)

const googleAuthEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"

func googleOAuthConfig(profile *googleProfile) *oauth2.Config {
	return &oauth2.Config{
		ClientID: profile.ClientID, ClientSecret: profile.ClientSecret,
		Endpoint: oauth2.Endpoint{AuthURL: googleAuthEndpoint, TokenURL: googleTokenEndpoint, AuthStyle: oauth2.AuthStyleInParams},
		Scopes:   []string{googleReadonly},
	}
}

func readGoogleDesktopClient(file string) (*googleProfile, error) {
	var doc struct {
		Installed *googleProfile `json:"installed"`
	}
	if e := readGoogleJSON(file, &doc); e != nil {
		return nil, e
	}
	if doc.Installed == nil || !doc.Installed.validClient() {
		return nil, errors.New("expected Google Desktop OAuth client")
	}
	return &googleProfile{Type: "authorized_user", ClientID: doc.Installed.ClientID, ClientSecret: doc.Installed.ClientSecret}, nil
}

func googleLoopback(host, state string, received chan<- string) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		if r.Method != http.MethodGet || r.Host != host || r.URL.Path != "/" {
			http.NotFound(w, r)
			return
		}
		query := r.URL.Query()
		if subtle.ConstantTimeCompare([]byte(query.Get("state")), []byte(state)) != 1 {
			http.Error(w, "无效的授权回调。请在 KOReader 中重新开始授权。", http.StatusBadRequest)
			return
		}
		code := query.Get("code")
		if query.Has("error") || len(code) > 4096 {
			code = ""
		}
		if code == "" {
			fmt.Fprintln(w, "Google 授权未完成。请返回 KOReader。")
		} else {
			fmt.Fprintln(w, "已收到 Google 授权。请返回 KOReader。")
		}
		select {
		case received <- code:
		default:
		}
	})
}

func authorizeGoogle(ctx context.Context, job string, profile *googleProfile) error {
	listener, e := net.Listen("tcp4", "127.0.0.1:0")
	if e != nil {
		return e
	}
	defer listener.Close()
	cfg := googleOAuthConfig(profile)
	host := listener.Addr().String()
	cfg.RedirectURL = "http://" + host
	state, verifier := oauth2.GenerateVerifier(), oauth2.GenerateVerifier()
	received := make(chan string, 1)
	server := &http.Server{
		Handler: googleLoopback(host, state, received), ReadHeaderTimeout: 4 * time.Second,
		WriteTimeout: 5 * time.Second, IdleTimeout: 4 * time.Second, MaxHeaderBytes: 8192,
	}
	defer server.Close()
	go server.Serve(listener)
	address := cfg.AuthCodeURL(state, oauth2.S256ChallengeOption(verifier), oauth2.AccessTypeOffline,
		oauth2.SetAuthURLParam("prompt", "consent select_account"))
	if e = publish(job, "auth.json", map[string]string{"url": address}); e != nil {
		return e
	}
	defer os.Remove(job + "/auth.json")
	var code string
	select {
	case <-ctx.Done():
		return ctx.Err()
	case code = <-received:
	}
	done, cancel := context.WithTimeout(context.Background(), time.Second)
	_ = server.Shutdown(done)
	cancel()
	if code == "" {
		return googleAuthorization
	}
	client := &http.Client{Timeout: 15 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	token, e := cfg.Exchange(context.WithValue(ctx, oauth2.HTTPClient, client), code, oauth2.VerifierOption(verifier))
	if e != nil || token.AccessToken == "" || token.RefreshToken == "" || !googleScopeAllowed(token) {
		return googleAuthorization
	}
	profile.RefreshToken, profile.Token = token.RefreshToken, token
	return nil
}
