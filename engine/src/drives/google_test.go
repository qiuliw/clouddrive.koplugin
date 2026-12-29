package main

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"golang.org/x/oauth2"
)

type googleFixture func(*http.Request) (*http.Response, error)

func TestGoogleDesktopAuthorization(t *testing.T) {
	file := filepath.Join(t.TempDir(), "client.json")
	const client = `{"installed":{"client_id":"mock.apps.googleusercontent.com","client_secret":"mock","auth_uri":"https://untrusted.invalid/"}}`
	if e := os.WriteFile(file, []byte(client), 0600); e != nil {
		t.Fatal(e)
	}
	profile, e := readGoogleDesktopClient(file)
	if e != nil || profile.RefreshToken != "" {
		t.Fatal("expected an unbound desktop client")
	}
	cfg := googleOAuthConfig(profile)
	cfg.RedirectURL = "http://127.0.0.1:43210"
	address, e := url.Parse(cfg.AuthCodeURL("fixed-state", oauth2.S256ChallengeOption(oauth2.GenerateVerifier()), oauth2.AccessTypeOffline))
	if e != nil {
		t.Fatal(e)
	}
	query := address.Query()
	if address.Host != "accounts.google.com" || query.Get("scope") != googleReadonly ||
		query.Get("redirect_uri") != cfg.RedirectURL || query.Get("state") != "fixed-state" ||
		query.Get("code_challenge_method") != "S256" || query.Get("access_type") != "offline" {
		t.Fatal("invalid desktop OAuth request")
	}
	codes := make(chan string, 1)
	handler := googleLoopback("127.0.0.1:43210", "fixed-state", codes)
	for _, request := range []string{"http://localhost:43210/?state=fixed-state&code=wrong-host",
		cfg.RedirectURL + "/?state=wrong&code=wrong-state"} {
		recorder := httptest.NewRecorder()
		handler.ServeHTTP(recorder, httptest.NewRequest(http.MethodGet, request, nil))
		if recorder.Code < 400 || len(codes) != 0 {
			t.Fatal("unmatched callback accepted")
		}
	}
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, httptest.NewRequest(http.MethodGet, cfg.RedirectURL+"/?state=fixed-state&code=fixture-code", nil))
	if recorder.Code != http.StatusOK || len(codes) != 1 || <-codes != "fixture-code" ||
		strings.Contains(recorder.Body.String(), "fixture-code") || recorder.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("authorization callback was not handled safely")
	}
}

func (f googleFixture) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }
func jsonFixture(body string) *http.Response {
	return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), ContentLength: int64(len(body))}
}

func TestDirectDriveListingAndMedia(t *testing.T) {
	expected := "EPUB"
	var pages int
	transport := googleFixture(func(req *http.Request) (*http.Response, error) {
		if req.URL.Host != "www.googleapis.com" || req.Header.Get("Authorization") != "Bearer mock" {
			t.Fatal("wrong API host or authentication")
		}
		switch req.URL.Path {
		case "/drive/v3/about":
			return jsonFixture(`{"user":{"permissionId":"person-id","emailAddress":"reader@example.invalid"}}`), nil
		case "/drive/v3/files":
			pages++
			if req.URL.Query().Get("q") != "'folder-id' in parents and trashed = false" {
				t.Fatal("wrong parent ID")
			}
			if pages == 1 {
				return jsonFixture(`{"nextPageToken":"next","files":[{"id":"dir-1","name":"小说","mimeType":"application/vnd.google-apps.folder"},{"id":"book-1","name":"同名.epub","mimeType":"application/epub+zip","size":"4"},{"id":"gdoc-1","name":"notes","mimeType":"application/vnd.google-apps.document"},{"id":"bad-1","name":"../outside.epub","mimeType":"application/epub+zip","size":"4"}]}`), nil
			}
			if req.URL.Query().Get("pageToken") != "next" {
				t.Fatal("wrong page token")
			}
			return jsonFixture(`{"files":[{"id":"book-2","name":"同名.epub","mimeType":"application/epub+zip","size":"4"}]}`), nil
		case "/drive/v3/files/book-2":
			if req.URL.Query().Get("alt") == "media" {
				return jsonFixture(expected), nil
			}
			return jsonFixture(`{"size":"4","mimeType":"application/epub+zip"}`), nil
		default:
			t.Fatalf("unexpected path %s", req.URL.Path)
			return nil, nil
		}
	})
	httpClient := &http.Client{Transport: transport}
	client := googleClient{googleAPI, &oauth2.Token{AccessToken: "mock"}, httpClient, httpClient}
	ctx := context.Background()
	account, e := client.account(ctx)
	if e != nil || !reflect.DeepEqual(account, map[string]string{"id": "person-id", "name": "reader@example.invalid"}) {
		t.Fatal("wrong account")
	}
	objects, e := client.list(ctx, "folder-id", "")
	if e != nil || len(objects) != 3 || !objects[0].Dir || !objects[1].Duplicate || !objects[2].Duplicate || objects[2].ID != "book-2" {
		t.Fatal("incorrect directory")
	}
	target := filepath.Join(t.TempDir(), "book.part")
	if e = client.get(ctx, "book-2", target); e != nil {
		t.Fatal(e)
	}
	data, e := os.ReadFile(target)
	if e != nil || string(data) != expected {
		t.Fatal("download was incomplete")
	}
	expected = "cut"
	incomplete := filepath.Join(filepath.Dir(target), "incomplete.part")
	if e = client.get(ctx, "book-2", incomplete); e == nil {
		t.Fatal("truncated file accepted")
	}
	if _, e = os.Stat(incomplete); !os.IsNotExist(e) {
		t.Fatal("partial file was not cleaned up")
	}
}

func TestGoogleAuthorizationFileAndRedirect(t *testing.T) {
	file := filepath.Join(t.TempDir(), "google-auth.json")
	valid := `{"type":"authorized_user","client_id":"mock.apps.googleusercontent.com","client_secret":"mock","refresh_token":"fake"}`
	if os.WriteFile(file, []byte(valid), 0600) != nil {
		t.Fatal("fixture")
	}
	if _, e := readGoogleProfile(file); e != nil {
		t.Fatal(e)
	}
	if os.WriteFile(file, []byte(strings.Replace(valid, "authorized_user", "service_account", 1)), 0600) != nil {
		t.Fatal("fixture")
	}
	if _, e := readGoogleProfile(file); e == nil {
		t.Fatal("service account imported")
	}
	for host, allowed := range map[string]bool{"www.googleapis.com": true, "files.googleusercontent.com": true, "www.googleapis.com.evil.invalid": false, "outside.invalid": false} {
		req := &http.Request{URL: &url.URL{Scheme: "https", Host: host}, Header: http.Header{"Authorization": {"Bearer mock"}}}
		e := googleMediaRedirect(req, nil)
		if (e == nil) != allowed {
			t.Fatal("incorrect redirect allowlist")
		}
		if allowed && host != "www.googleapis.com" && req.Header.Get("Authorization") != "" {
			t.Fatal("credentials crossed origins")
		}
	}
}
