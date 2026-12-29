// SPDX-License-Identifier: MIT
package main

// Google Drive uses its public v3 REST API. Only the explicitly selected
// authorized-user credential and the plugin's own legacy profile are opened.
import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"golang.org/x/oauth2"
)

const (
	googleAPI           = "https://www.googleapis.com/drive/v3"
	googleTokenEndpoint = "https://oauth2.googleapis.com/token"
	googleReadonly      = "https://www.googleapis.com/auth/drive.readonly"
	googleProfileName   = "google-auth.json"
	googleFolder        = "application/vnd.google-apps.folder"
)

var googleID = regexp.MustCompile("^[A-Za-z0-9_-]{1,256}$")
var googleClientID = regexp.MustCompile("^[A-Za-z0-9_.-]+\\.apps\\.googleusercontent\\.com$")

type googleProfile struct {
	Type         string        `json:"type"`
	ClientID     string        `json:"client_id"`
	ClientSecret string        `json:"client_secret"`
	RefreshToken string        `json:"refresh_token"`
	Root         string        `json:"root_folder_id,omitempty"`
	SharedDrive  string        `json:"drive_id,omitempty"`
	Token        *oauth2.Token `json:"cached_token,omitempty"`
}

type googleItem struct {
	ID       string    `json:"id"`
	Name     string    `json:"name"`
	MIME     string    `json:"mimeType"`
	Size     string    `json:"size"`
	Modified time.Time `json:"modifiedTime"`
}

type googleEntry struct {
	entry
	ID        string `json:"id"`
	Duplicate bool   `json:"duplicate,omitempty"`
}

type googleDirectory struct {
	Files []googleItem `json:"files"`
	Next  string       `json:"nextPageToken"`
}

func readGoogleJSON(file string, value any) error {
	info, e := os.Stat(file)
	if e != nil || !info.Mode().IsRegular() || info.Size() > 65536 {
		return errors.New("unsupported credential file")
	}
	in, e := os.Open(file)
	if e != nil {
		return e
	}
	defer in.Close()
	return json.NewDecoder(io.LimitReader(in, 65536)).Decode(value)
}

func readGoogleProfile(file string) (*googleProfile, error) {
	var profile googleProfile
	if e := readGoogleJSON(file, &profile); e != nil {
		return nil, e
	}
	if !profile.valid() {
		return nil, errors.New("expected authorized_user credentials")
	}
	return &profile, nil
}

func (p *googleProfile) valid() bool {
	return p.Type == "authorized_user" && p.validClient() &&
		p.RefreshToken != "" && len(p.RefreshToken) < 8192 &&
		(p.Root == "" || googleID.MatchString(p.Root)) && (p.SharedDrive == "" || googleID.MatchString(p.SharedDrive))
}

func (p *googleProfile) validClient() bool {
	return len(p.ClientID) < 256 && googleClientID.MatchString(p.ClientID) &&
		p.ClientSecret != "" && len(p.ClientSecret) < 512
}

func legacyGoogleProfile(file string) (*googleProfile, error) {
	items, e := profiles(file, "drive")
	if e != nil {
		return nil, e
	}
	values := items["library"]
	if values == nil {
		return nil, errors.New("Google Drive profile missing")
	}
	var token oauth2.Token
	if json.Unmarshal([]byte(values["token"]), &token) != nil {
		return nil, errors.New("legacy authorization unavailable")
	}
	p := &googleProfile{
		Type: "authorized_user", ClientID: values["client_id"], ClientSecret: values["client_secret"],
		RefreshToken: token.RefreshToken, Root: values["root_folder_id"], SharedDrive: values["team_drive"], Token: &token,
	}
	if !p.valid() {
		return nil, errors.New("Google client configuration missing")
	}
	return p, nil
}

func googleMediaRedirect(req *http.Request, via []*http.Request) error {
	if len(via) > 4 || req.URL.Scheme != "https" || req.URL.User != nil || req.URL.Port() != "" ||
		!(req.URL.Host == "www.googleapis.com" || strings.HasSuffix(req.URL.Host, ".googleusercontent.com") ||
			req.URL.Host == "drive.usercontent.google.com") {
		return http.ErrUseLastResponse
	}
	if req.URL.Host != "www.googleapis.com" {
		req.Header.Del("Authorization")
	}
	return nil
}

type googleClient struct {
	api   string
	token *oauth2.Token
	http  *http.Client
	media *http.Client
}

func newGoogleClient(ctx context.Context, profile *googleProfile) (*googleClient, error) {
	refresh := &http.Client{Timeout: 15 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	config := googleOAuthConfig(profile)
	token := profile.Token
	if token == nil {
		token = &oauth2.Token{RefreshToken: profile.RefreshToken}
	}
	token, e := config.TokenSource(context.WithValue(ctx, oauth2.HTTPClient, refresh), token).Token()
	if e != nil {
		return nil, e
	}
	if !googleScopeAllowed(token) {
		return nil, googleAuthorization
	}
	if token.RefreshToken != "" {
		profile.RefreshToken = token.RefreshToken
	}
	profile.Token = token
	return &googleClient{api: googleAPI, token: token, http: refresh,
		media: &http.Client{Timeout: 30 * time.Minute, CheckRedirect: googleMediaRedirect}}, nil
}

func googleScopeAllowed(token *oauth2.Token) bool {
	scopes, ok := token.Extra("scope").(string)
	if !ok || scopes == "" {
		return true
	}
	for _, scope := range strings.Fields(scopes) {
		if scope == googleReadonly || scope == "https://www.googleapis.com/auth/drive" {
			return true
		}
	}
	return false
}

func (g *googleClient) request(ctx context.Context, endpoint string, query url.Values) (*http.Request, error) {
	address := g.api + endpoint
	if len(query) > 0 {
		address += "?" + query.Encode()
	}
	request, e := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if e == nil {
		g.token.SetAuthHeader(request)
	}
	return request, e
}

var googleAuthorization = errors.New("Google authorization unavailable")

func (g *googleClient) json(ctx context.Context, endpoint string, query url.Values, value any) error {
	request, e := g.request(ctx, endpoint, query)
	if e != nil {
		return e
	}
	response, e := g.http.Do(request)
	if e != nil {
		return e
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(response.Body, 16384))
		if response.StatusCode == http.StatusUnauthorized ||
			(response.StatusCode == http.StatusForbidden && (strings.Contains(string(body), "insufficientPermissions") ||
				strings.Contains(string(body), "ACCESS_TOKEN_SCOPE_INSUFFICIENT"))) {
			return googleAuthorization
		}
		return fmt.Errorf("Google API status %d", response.StatusCode)
	}
	return json.NewDecoder(io.LimitReader(response.Body, 16<<20)).Decode(value)
}

func (g *googleClient) account(ctx context.Context) (map[string]string, error) {
	var about struct {
		User struct {
			ID    string `json:"permissionId"`
			Email string `json:"emailAddress"`
			Name  string `json:"displayName"`
		} `json:"user"`
	}
	if e := g.json(ctx, "/about", url.Values{"fields": {"user(permissionId,emailAddress,displayName)"}}, &about); e != nil {
		return nil, e
	}
	name := about.User.Email
	if name == "" {
		name = about.User.Name
	}
	return map[string]string{"id": about.User.ID, "name": name}, nil
}

func (g *googleClient) list(ctx context.Context, parent, sharedDrive string) ([]googleEntry, error) {
	query := url.Values{
		"q":        {"'" + parent + "' in parents and trashed = false"},
		"fields":   {"nextPageToken,files(id,name,mimeType,size,modifiedTime)"},
		"pageSize": {"1000"}, "orderBy": {"name"}, "supportsAllDrives": {"true"}, "includeItemsFromAllDrives": {"true"},
	}
	if sharedDrive != "" {
		query.Set("corpora", "drive")
		query.Set("driveId", sharedDrive)
	}
	result := make([]googleEntry, 0)
	counts := map[string]int{}
	pages := map[string]bool{}
	ids := map[string]bool{}
	for {
		var reply googleDirectory
		if e := g.json(ctx, "/files", query, &reply); e != nil {
			return nil, e
		}
		for _, item := range reply.Files {
			if !googleID.MatchString(item.ID) || ids[item.ID] || !valid("/"+item.Name) ||
				path.Base(item.Name) != item.Name || item.Name == "." || item.Name == ".." || item.Name == "" {
				continue
			}
			dir := item.MIME == googleFolder
			if !dir && strings.HasPrefix(item.MIME, "application/vnd.google-apps.") {
				continue
			}
			size, _ := strconv.ParseInt(item.Size, 10, 64)
			if !dir && size <= 0 {
				continue
			}
			result = append(result, googleEntry{entry: entry{item.Name, dir, size, item.Modified.Unix()}, ID: item.ID})
			counts[item.Name]++
			ids[item.ID] = true
		}
		if reply.Next == "" {
			break
		}
		if pages[reply.Next] || len(pages) >= 100 {
			return nil, errors.New("invalid Google Drive pagination")
		}
		pages[reply.Next] = true
		query.Set("pageToken", reply.Next)
	}
	for i := range result {
		result[i].Duplicate = counts[result[i].Name] > 1
	}
	return result, nil
}

func (g *googleClient) get(ctx context.Context, id, dest string) error {
	var item googleItem
	if e := g.json(ctx, "/files/"+id, url.Values{"fields": {"size,mimeType"}, "supportsAllDrives": {"true"}}, &item); e != nil {
		return e
	}
	size, e := strconv.ParseInt(item.Size, 10, 64)
	if e != nil || size <= 0 || size > 1<<52 || strings.HasPrefix(item.MIME, "application/vnd.google-apps.") {
		return errors.New("file unavailable")
	}
	request, e := g.request(ctx, "/files/"+id, url.Values{"alt": {"media"}, "supportsAllDrives": {"true"}})
	if e != nil {
		return e
	}
	response, e := g.media.Do(request)
	if e != nil {
		return e
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK || (response.ContentLength >= 0 && response.ContentLength != size) {
		return errors.New("unexpected download response")
	}
	out, e := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if e != nil {
		return e
	}
	n, e := io.Copy(out, io.LimitReader(response.Body, size+1))
	if out.Close() != nil || e != nil || n != size {
		_ = os.Remove(dest)
		return errors.New("incomplete Google Drive download")
	}
	return nil
}

func googleRun(ctx context.Context, action, base, job string, args []string) int {
	profilePath := filepath.Join(base, googleProfileName)
	var profile *googleProfile
	var e error
	var importing, migrated bool
	switch action {
	case "login":
		switch {
		case len(args) == 4:
			profile, e = readGoogleDesktopClient(args[3])
		case regular(profilePath):
			profile, e = readGoogleProfile(profilePath)
		default:
			profile, e = legacyGoogleProfile(filepath.Join(base, "rclone.conf"))
		}
		if e != nil {
			return 12
		}
		login, cancel := context.WithTimeout(ctx, 5*time.Minute)
		e = authorizeGoogle(login, job, profile)
		cancel()
		if e != nil {
			return 3
		}
		importing = true
	case "import_google":
		if len(args) != 4 {
			return 1
		}
		importing = true
		profile, e = readGoogleProfile(args[3])
		if e != nil {
			return 12
		}
		// Ignore any cached access token from the selected document.
		profile.Token = nil
	case "list", "get":
		if len(args) != 4 || !strings.HasPrefix(args[3], "/") {
			return 1
		}
		if regular(profilePath) {
			profile, e = readGoogleProfile(profilePath)
		} else if legacy := filepath.Join(base, "rclone.conf"); regular(legacy) {
			migrated = true
			profile, e = legacyGoogleProfile(legacy)
		} else {
			return 4
		}
		if e != nil {
			return 4
		}
	default:
		return 1
	}
	oldToken := profile.Token
	client, e := newGoogleClient(ctx, profile)
	if e != nil {
		return 4
	}
	if importing {
		if _, e = client.account(ctx); e != nil {
			if errors.Is(e, googleAuthorization) {
				return 4
			}
			return 5
		}
	}
	if importing || migrated || oldToken != profile.Token {
		if e = publish(job, googleProfileName, profile); e != nil {
			return 2
		}
		if e = os.Rename(filepath.Join(job, googleProfileName), profilePath); e != nil {
			return 2
		}
	}
	if importing {
		return 0
	}
	id := strings.TrimPrefix(args[3], "/")
	if id == "" && action == "list" {
		switch {
		case profile.Root != "":
			id = profile.Root
		case profile.SharedDrive != "":
			id = profile.SharedDrive
		default:
			id = "root"
		}
		lookup, cancel := context.WithTimeout(ctx, 6*time.Second)
		if account, error := client.account(lookup); error == nil {
			_ = publish(job, "account.json", account)
		}
		cancel()
	}
	if !googleID.MatchString(id) {
		return 1
	}
	if action == "list" {
		entries, error := client.list(ctx, id, profile.SharedDrive)
		if errors.Is(error, googleAuthorization) {
			return 4
		}
		if error != nil {
			return 5
		}
		if publish(job, "list.json", entries) != nil {
			return 2
		}
		return 0
	}
	if e = client.get(ctx, id, filepath.Join(job, "book.part")); e != nil {
		return 6
	}
	return 0
}
