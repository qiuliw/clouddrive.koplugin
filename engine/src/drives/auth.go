// SPDX-License-Identifier: MIT
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/rclone/rclone/fs/config"
	"github.com/unknwon/goconfig"
	"golang.org/x/oauth2"
)

const (
	dropboxClient = "5jcck7diasz0rqy" // The public app ID distributed by rclone's Dropbox backend.
	msOrigin      = "https://login.microsoftonline.com"
	msEndpoint    = msOrigin + "/common/oauth2/v2.0"
	msCallback    = msOrigin + "/common/oauth2/nativeclient"
)

// No authorization URLs or codes are sent via argv, browser launchers, or logs.
func authorize(ctx context.Context, kind, clientID, job string, input io.Reader) (map[string]string, error) {
	settings := map[string]string{"type": kind}
	cfg := &oauth2.Config{}
	options := []oauth2.AuthCodeOption{}
	switch kind {
	case "dropbox":
		cfg.ClientID = dropboxClient
		cfg.Scopes = []string{"files.metadata.read", "files.content.read", "account_info.read"}
		cfg.Endpoint = oauth2.Endpoint{AuthURL: "https://www.dropbox.com/oauth2/authorize", TokenURL: "https://api.dropboxapi.com/oauth2/token", AuthStyle: oauth2.AuthStyleInParams}
		options = append(options, oauth2.SetAuthURLParam("token_access_type", "offline"))
	case "onedrive":
		if !regexp.MustCompile("(?i)^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$").MatchString(clientID) {
			return nil, errors.New("invalid client ID")
		}
		cfg.ClientID = clientID
		cfg.RedirectURL = msCallback
		cfg.Scopes = []string{"Files.Read", "offline_access"}
		cfg.Endpoint = oauth2.Endpoint{AuthURL: msEndpoint + "/authorize", TokenURL: msEndpoint + "/token", AuthStyle: oauth2.AuthStyleInParams}
		settings["access_scopes"] = "Files.Read offline_access"
	default:
		return nil, errors.New("interactive authorization unavailable")
	}
	settings["client_id"] = cfg.ClientID
	verifier := oauth2.GenerateVerifier()
	state := oauth2.GenerateVerifier()
	options = append(options, oauth2.S256ChallengeOption(verifier))
	if e := publish(job, "auth.json", map[string]string{"url": cfg.AuthCodeURL(state, options...)}); e != nil {
		return nil, e
	}
	scanner := bufio.NewScanner(io.LimitReader(input, 4097))
	scanner.Buffer(make([]byte, 4097), 4097)
	if !scanner.Scan() {
		return nil, errors.New("authorization canceled")
	}
	reply := strings.TrimSpace(scanner.Text())
	if reply == "" || len(reply) > 4096 {
		return nil, errors.New("invalid reply")
	}
	if kind == "onedrive" {
		u, e := url.Parse(reply)
		if e != nil || u.Scheme != "https" || u.Host != "login.microsoftonline.com" || u.Path != "/common/oauth2/nativeclient" || u.User != nil || u.Fragment != "" ||
			u.Query().Get("state") != state || u.Query().Has("error") {
			return nil, errors.New("invalid authorization callback")
		}
		reply = u.Query().Get("code")
		if reply == "" {
			return nil, errors.New("missing authorization code")
		}
	} else if strings.IndexFunc(reply, func(r rune) bool { return r < 33 || r > 126 }) >= 0 {
		return nil, errors.New("invalid authorization code")
	}
	ctx = context.WithValue(ctx, oauth2.HTTPClient, &http.Client{Timeout: 25 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }})
	token, e := cfg.Exchange(ctx, reply, oauth2.VerifierOption(verifier))
	if e != nil || token.AccessToken == "" || token.RefreshToken == "" {
		return nil, errors.New("token exchange failed")
	}
	if kind == "onedrive" {
		if e = oneDriveHome(ctx, token, settings); e != nil {
			return nil, e
		}
	}
	data, e := json.Marshal(token)
	if e != nil {
		return nil, e
	}
	settings["token"] = string(data)
	return settings, nil
}

func oneDriveHome(ctx context.Context, token *oauth2.Token, settings map[string]string) error {
	req, e := http.NewRequestWithContext(ctx, "GET", "https://graph.microsoft.com/v1.0/me/drive", nil)
	if e != nil {
		return e
	}
	token.SetAuthHeader(req)
	client := http.Client{Timeout: 25 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, e := client.Do(req)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	var drive struct {
		ID   string `json:"id"`
		Type string `json:"driveType"`
	}
	if resp.StatusCode != 200 || json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&drive) != nil || drive.ID == "" ||
		(drive.Type != "personal" && drive.Type != "business") {
		return errors.New("OneDrive unavailable")
	}
	settings["drive_id"] = drive.ID
	settings["drive_type"] = drive.Type
	return nil
}

func publish(dir, name string, value any) error {
	data, e := json.Marshal(value)
	if e != nil {
		return e
	}
	tmp := filepath.Join(dir, name+".tmp")
	if e = os.WriteFile(tmp, data, 0600); e != nil {
		return e
	}
	return os.Rename(tmp, filepath.Join(dir, name))
}

func profiles(filename, kind string) (map[string]map[string]string, error) {
	in, e := os.Open(filename)
	if e != nil {
		return nil, e
	}
	defer in.Close()
	st, e := in.Stat()
	if e != nil || !st.Mode().IsRegular() || st.Size() > 1<<20 {
		return nil, errors.New("invalid config file")
	}
	source, e := goconfig.LoadFromReader(io.LimitReader(in, 1<<20))
	if e != nil {
		return nil, e
	}
	items := map[string]map[string]string{}
	for _, name := range source.GetSectionList() {
		section, e := source.GetSection(name)
		if e != nil || section["type"] != kind {
			continue
		}
		var token oauth2.Token
		if json.Unmarshal([]byte(section["token"]), &token) != nil || token.AccessToken == "" || token.RefreshToken == "" {
			continue
		}
		if section["auth_url"] != "" || section["token_url"] != "" {
			continue
		}
		result := map[string]string{"type": kind, "token": section["token"]}
		keys := []string{"client_id", "client_secret"}
		switch kind {
		case "drive":
			keys = append(keys, "root_folder_id", "team_drive", "scope")
			result["skip_gdocs"] = "true"
		case "onedrive":
			if section["drive_id"] == "" {
				continue
			}
			keys = append(keys, "drive_id", "drive_type", "region", "tenant", "access_scopes", "root_folder_id")
		}
		for _, key := range keys {
			if value := section[key]; value != "" && !strings.ContainsAny(value, "\r\n") {
				result[key] = value
			}
		}
		items[name] = result
	}
	return items, nil
}

func saveProfile(job, profile string, settings map[string]string) error {
	if settings == nil {
		return errors.New("missing profile")
	}
	tmp := filepath.Join(job, "rclone.conf")
	defer os.Remove(tmp)
	if config.SetConfigPath(tmp) != nil {
		return errors.New("profile path")
	}
	for name, value := range settings {
		config.LoadedData().SetValue("library", name, value)
	}
	config.SaveConfig()
	if !regular(tmp) {
		return errors.New("profile not saved")
	}
	return os.Rename(tmp, profile)
}
