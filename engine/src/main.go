// SPDX-License-Identifier: Apache-2.0
// CloudDrive's narrow, non-server entry point for qwerprog/pan-tools.
// Build as ./cmd/clouddrive under the pinned upstream source tree. The client
// alone handles authentication. No raw login data is exchanged with the UI.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unicode"

	"github.com/qjfoidnh/BaiduPCS-Go/baidupcs"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/cliapp"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/pcscommand"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/pcsconfig"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/pcsfunctions/pcsdownload"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/pcsfunctions/pcsupload"
	"github.com/qjfoidnh/BaiduPCS-Go/internal/ui"
	"golang.org/x/sys/unix"
)

type entry struct {
	Name  string `json:"name"`
	Dir   bool   `json:"dir"`
	Size  int64  `json:"size"`
	Mtime int64  `json:"mtime"`
}

func isAndroid() bool {
	if os.Getenv("ANDROID_ROOT") != "" {
		return true
	}
	_, err := os.Stat("/system/build.prop")
	return err == nil
}

func initAndroidEnv() {
	if !isAndroid() {
		return
	}
	if os.Getenv("SSL_CERT_DIR") == "" {
		var dirs []string
		for _, dir := range []string{"/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"} {
			if st, err := os.Stat(dir); err == nil && st.IsDir() {
				dirs = append(dirs, dir)
			}
		}
		if len(dirs) > 0 {
			_ = os.Setenv("SSL_CERT_DIR", strings.Join(dirs, ":"))
		}
	}
	if _, err := os.Stat("/etc/resolv.conf"); err == nil {
		return
	}
	var servers []string
	for _, prop := range []string{"net.dns1", "net.dns2"} {
		if out, err := exec.Command("/system/bin/getprop", prop).Output(); err == nil {
			ip := strings.TrimSpace(string(out))
			if net.ParseIP(ip) != nil {
				servers = append(servers, net.JoinHostPort(ip, "53"))
			}
		}
	}
	servers = append(servers, "223.5.5.5:53", "119.29.29.29:53", "8.8.8.8:53", "1.1.1.1:53")
	net.DefaultResolver = &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			d := &net.Dialer{Timeout: 5 * time.Second}
			var lastErr error
			for _, addr := range servers {
				conn, err := d.DialContext(ctx, network, addr)
				if err == nil {
					return conn, nil
				}
				lastErr = err
			}
			return nil, lastErr
		},
	}
}

func regular(file string) bool {
	s, err := os.Lstat(file)
	return err == nil && s.Mode().IsRegular() && s.Size() > 0
}
func validPath(p string) bool {
	return path.IsAbs(p) && path.Clean(p) == p && !strings.Contains(p, "\\") && strings.IndexFunc(p, unicode.IsControl) < 0
}
func allowed(u *url.URL) bool {
	h := strings.ToLower(u.Hostname())
	return u.Scheme == "https" && u.User == nil && (u.Port() == "" || u.Port() == "443") &&
		(strings.HasSuffix(h, ".baidu.com") || strings.HasSuffix(h, ".baidupcs.com") || strings.HasSuffix(h, ".bcebos.com") || strings.HasSuffix(h, ".baidubce.com"))
}
func save(body io.Reader, dest string, size int64) error {
	f, err := os.OpenFile(dest, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	n, err := io.Copy(f, io.LimitReader(body, size+1))
	cerr := f.Close()
	if err != nil || cerr != nil || n != size {
		os.Remove(dest)
		return errors.New("incomplete")
	}
	return nil
}
func fetch(pcs *baidupcs.BaiduPCS, remote, out string, size int64) error {
	// Use a single HTTPS stream to preserve byte progress and avoid preallocation.
	// Cookie policy remains with the upstream client and Go's HTTP cookie jar.
	return pcs.DownloadFile(remote, func(raw string, jar http.CookieJar) error {
		client := &http.Client{Jar: jar, Timeout: 30 * time.Minute,
			CheckRedirect: func(req *http.Request, via []*http.Request) error {
				if len(via) > 8 || !allowed(req.URL) {
					return errors.New("redirect refused")
				}
				return nil
			}}
		get := func(address, agent string) error {
			req, err := http.NewRequest("GET", address, nil)
			if err != nil || !allowed(req.URL) {
				return errors.New("invalid URL")
			}
			if agent != "" {
				req.Header.Set("User-Agent", agent)
			}
			resp, err := client.Do(req)
			if err != nil {
				return err
			}
			defer resp.Body.Close()
			typ := strings.ToLower(resp.Header.Get("Content-Type"))
			if resp.StatusCode != 200 || (resp.ContentLength >= 0 && resp.ContentLength != size) ||
				strings.Contains(typ, "application/json") {
				return errors.New("unexpected response")
			}
			return save(resp.Body, out, size)
		}
		links, err := pcsdownload.GetLocateDownloadLinks(pcs, remote)
		if err == nil && len(links) > 0 {
			if get(links[0].String(), pcsconfig.Config.PanUA) == nil {
				return nil
			}
		}
		return get(raw, pcsconfig.Config.PCSUA)
	})
}

func uploadTarget(directory, local string) (string, int64, bool) {
	if !validPath(directory) || !filepath.IsAbs(local) || filepath.Clean(local) != local ||
		strings.TrimSpace(local) != local {
		return "", 0, false
	}
	file, err := os.Lstat(local)
	target := path.Join(directory, filepath.Base(local))
	if err != nil || !file.Mode().IsRegular() || file.Size() <= 0 ||
		file.Size() > baidupcs.MaxUploadSize || !validPath(target) {
		return "", 0, false
	}
	return target, file.Size(), true
}

func upload(pcs *baidupcs.BaiduPCS, directory, local, target string, size int64) int {
	if _, err := pcs.FilesDirectoriesMeta(target); err == nil {
		return 13 // The user selected an upload, not an overwrite.
	} else {
		switch err.GetRemoteErrCode() {
		case 31066, -9: // Missing target
		case -6, 111, 31024:
			return 4
		default:
			return 6
		}
	}
	ui.SetQuiet(true)
	options := &pcscommand.UploadOptions{
		Parallel: 1, Load: 1, MaxRetry: 1, NoRapidUpload: true,
		Policy: baidupcs.SkipPolicy, DisableWildcard: true,
	}
	if pcscommand.RunUpload([]string{local}, directory, options) != nil {
		return 6
	}
	meta, err := pcs.FilesDirectoriesMeta(target)
	if err != nil || meta == nil || meta.Isdir || meta.Size != size {
		return 6
	}
	return 0
}

func run(args []string) int {
	if len(args) < 3 {
		return 1
	}
	action, base, nonce := args[0], filepath.Clean(args[1]), args[2]
	if !filepath.IsAbs(base) || filepath.Base(base) != ".clouddrive-baidu" || !regexp.MustCompile("^[0-9a-fA-F]{32}$").MatchString(nonce) {
		return 1
	}
	if err := os.Mkdir(base, 0700); err != nil && !os.IsExist(err) {
		return 2
	}
	st, err := os.Lstat(base)
	if err != nil || !st.IsDir() || (!isAndroid() && st.Mode().Perm()&0077 != 0) {
		return 2
	}
	profile := filepath.Join(base, pcsconfig.ConfigName)
	if action == "logout" {
		if err := os.Remove(profile); err != nil && !os.IsNotExist(err) {
			return 2
		}
		return 0
	}
	job := filepath.Join(base, nonce)
	if err := os.Mkdir(job, 0700); err != nil {
		return 2
	}
	// Stop waiting for authorization or downloads when KOReader has quit.
	parent := os.Getppid()
	go func() {
		for range time.Tick(2 * time.Second) {
			if os.Getppid() != parent || parent == 1 {
				for _, name := range []string{"qrcode.png", pcsconfig.ConfigName, pcsupload.UploadingFileName, "list.json", "account.json", "book.part"} {
					os.Remove(filepath.Join(job, name))
				}
				os.Remove(job)
				os.Exit(9)
			}
		}
	}()
	if action == "login" {
		if os.Setenv(pcsconfig.EnvConfigDir, job) != nil {
			return 2
		}
		// Keep the previous profile until the new confirmation succeeds.
		defer os.Remove(filepath.Join(job, "qrcode.png"))
		tmp := filepath.Join(job, pcsconfig.ConfigName)
		defer os.Remove(tmp)
		err := cliapp.Run("clouddrive", []string{"pant", "--no-color", "-q", "login", "-qr"})
		if err != nil || !regular(tmp) || pcsconfig.Config.NumLogins() == 0 {
			return 3
		}
		if (!isAndroid() && os.Chmod(tmp, 0600) != nil) || os.Rename(tmp, profile) != nil {
			return 2
		}
		return 0
	}
	var target string
	var uploadSize int64
	if action == "put" {
		if len(args) != 5 {
			return 1
		}
		var ok bool
		target, uploadSize, ok = uploadTarget(args[3], args[4])
		if !ok {
			return 1
		}
	} else if len(args) != 4 || (action != "list" && action != "get") || !validPath(args[3]) {
		return 1
	}
	remote := args[3]
	if !regular(profile) {
		return 4
	}
	configDir := base
	if action == "put" {
		data, err := os.ReadFile(profile)
		if err != nil || os.WriteFile(filepath.Join(job, pcsconfig.ConfigName), data, 0600) != nil {
			return 2
		}
		configDir = job
		defer os.Remove(filepath.Join(job, pcsconfig.ConfigName))
		defer os.Remove(filepath.Join(job, pcsupload.UploadingFileName))
	}
	if os.Setenv(pcsconfig.EnvConfigDir, configDir) != nil {
		return 2
	}
	cfg := pcsconfig.Config
	if cfg.Init() != nil || cfg.NumLogins() == 0 || cfg.ActiveUser().UID == 0 {
		return 4
	}
	defer cfg.Close()
	if !cfg.EnableHTTPS || cfg.Proxy != "" {
		return 4
	}
	pcs := pcscommand.GetBaiduPCS()
	if action == "put" {
		return upload(pcs, remote, args[4], target, uploadSize)
	}
	if action == "list" {
		if remote == "/" {
			user := cfg.ActiveUser()
			if data, e := json.Marshal(map[string]string{"id": strconv.FormatUint(user.UID, 10), "name": user.Name}); e == nil {
				_ = os.WriteFile(filepath.Join(job, "account.json"), data, 0600)
			}
		}
		files, e := pcs.FilesDirectoriesList(remote, baidupcs.DefaultOrderOptions)
		if e != nil {
			switch e.GetRemoteErrCode() {
			case -6, 111, 31024:
				return 4
			}
			return 5
		}
		result := make([]entry, 0, len(files))
		for _, v := range files {
			if v == nil || v.Filename == "" || v.Filename == "." || v.Filename == ".." || strings.Contains(v.Filename, "/") || !validPath(path.Join(remote, v.Filename)) {
				continue
			}
			result = append(result, entry{v.Filename, v.Isdir, v.Size, v.Mtime})
		}
		data, err := json.Marshal(result)
		if err != nil || os.WriteFile(filepath.Join(job, "list.json"), data, 0600) != nil {
			return 2
		}
		return 0
	}
	if remote == "/" {
		return 1
	}
	meta, e := pcs.FilesDirectoriesMeta(remote)
	if e != nil || meta == nil || meta.Isdir || meta.Size <= 0 || meta.Size > 1<<52 {
		return 6
	}
	if fetch(pcs, remote, filepath.Join(job, "book.part"), meta.Size) != nil {
		return 6
	}
	return 0
}
func main() {
	syscall.Umask(0077)
	initAndroidEnv()
	// Never put client diagnostics, account names or the terminal QR in KOReader logs.
	null, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		os.Exit(2)
	}
	for _, fd := range []int{0, 1, 2} {
		if unix.Dup2(int(null.Fd()), fd) != nil {
			os.Exit(2)
		}
	}
	os.Unsetenv("PANT_VERBOSE")
	os.Exit(run(os.Args[1:]))
}
