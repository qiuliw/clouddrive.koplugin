package main

import (
	"context"
	"encoding/json"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestAuthorizationRequest(t *testing.T) {
	for _, kind := range []string{"dropbox", "onedrive"} {
		t.Run(kind, func(t *testing.T) {
			dir := t.TempDir()
			_, err := authorize(context.Background(), kind, "8d474cf9-d44a-4dc0-af3b-bd98bf848dba", dir, strings.NewReader(""))
			if err == nil {
				t.Fatal("accepted empty reply")
			}
			data, err := os.ReadFile(filepath.Join(dir, "auth.json"))
			if err != nil {
				t.Fatal(err)
			}
			var message map[string]string
			if json.Unmarshal(data, &message) != nil {
				t.Fatal("authorization descriptor")
			}
			u, err := url.Parse(message["url"])
			if err != nil || u.Scheme != "https" {
				t.Fatal("malformed authorization URL")
			}
			q := u.Query()
			if q.Get("code_challenge_method") != "S256" || len(q.Get("code_challenge")) < 43 || q.Get("state") == "" || q.Has("code_verifier") || q.Has("client_secret") || strings.Contains(strings.ToLower(q.Get("scope")), "write") {
				t.Fatal("OAuth parameters")
			}
			if kind == "dropbox" && (u.Host != "www.dropbox.com" || q.Has("redirect_uri") || q.Get("token_access_type") != "offline") {
				t.Fatal("Dropbox mobile code parameters")
			}
			if kind == "onedrive" && (u.Host != "login.microsoftonline.com" || q.Get("redirect_uri") != msCallback) {
				t.Fatal("Microsoft registered callback")
			}
		})
	}
}

func TestGoogleProfileImport(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "rclone.conf")
	profile := `[books]
type = drive
scope = drive.readonly
root_folder_id = library
token = {"access_token":"synthetic-access","refresh_token":"synthetic-refresh"}
[untrusted]
type = drive
token_url = https://not-a-provider.invalid
token = {"access_token":"synthetic-access","refresh_token":"synthetic-refresh"}
[other]
type = dropbox
token = {"access_token":"synthetic-access","refresh_token":"synthetic-refresh"}
`
	if err := os.WriteFile(file, []byte(profile), 0600); err != nil {
		t.Fatal(err)
	}
	items, err := profiles(file, "drive")
	if err != nil || len(items) != 1 || items["books"]["root_folder_id"] != "library" || items["books"]["skip_gdocs"] != "true" {
		t.Fatal("profile filtering")
	}
}
