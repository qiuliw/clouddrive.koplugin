// SPDX-License-Identifier: MIT
// CloudDrive uses Google Drive v3 directly and embeds the OneDrive and Dropbox backends from rclone.
package main

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"syscall"
	"time"
	"unicode"

	_ "github.com/rclone/rclone/backend/dropbox"
	_ "github.com/rclone/rclone/backend/onedrive"
	"github.com/rclone/rclone/fs"
	"github.com/rclone/rclone/fs/config"
	"github.com/rclone/rclone/fs/config/configfile"
	"golang.org/x/sys/unix"
)

type entry struct {
	Name  string `json:"name"`
	Dir   bool   `json:"dir"`
	Size  int64  `json:"size"`
	Mtime int64  `json:"mtime"`
}

var providers = map[string]string{".clouddrive-dropbox": "dropbox", ".clouddrive-google": "drive", ".clouddrive-onedrive": "onedrive"}

func valid(s string) bool {
	return path.IsAbs(s) && path.Clean(s) == s && !strings.Contains(s, "\\") && strings.IndexFunc(s, unicode.IsControl) < 0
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

func regular(s string) bool {
	st, e := os.Lstat(s)
	return e == nil && st.Mode().IsRegular() && (isAndroid() || st.Mode().Perm()&0077 == 0) && st.Size() > 0
}
func run(args []string) int {
	if len(args) < 3 {
		return 1
	}
	action, base, nonce := args[0], filepath.Clean(args[1]), args[2]
	kind := providers[filepath.Base(base)]
	if !filepath.IsAbs(base) || kind == "" || !regexp.MustCompile("^[A-Fa-f0-9]{32}$").MatchString(nonce) {
		return 1
	}
	if e := os.Mkdir(base, 0700); e != nil && !os.IsExist(e) {
		return 2
	}
	st, e := os.Lstat(base)
	if e != nil || !st.IsDir() || (!isAndroid() && st.Mode().Perm()&0077 != 0) {
		return 2
	}
	profile := filepath.Join(base, "rclone.conf")
	if action == "logout" {
		files := []string{profile}
		if kind == "drive" {
			files = append(files, filepath.Join(base, googleProfileName))
		}
		for _, file := range files {
			if e := os.Remove(file); e != nil && !os.IsNotExist(e) {
				return 2
			}
		}
		return 0
	}
	job := filepath.Join(base, nonce)
	if os.Mkdir(job, 0700) != nil {
		return 2
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Minute)
	defer cancel()
	// Stop waiting for authorization or downloads when KOReader has quit.
	parent := os.Getppid()
	go func() {
		for range time.Tick(2 * time.Second) {
			if os.Getppid() != parent || parent == 1 {
				for _, name := range []string{"auth.json", "auth.json.tmp", "profiles.json", "profiles.json.tmp", "account.json", "account.json.tmp", "rclone.conf", "list.json", "list.json.tmp", "book.part", "google-auth.json", "google-auth.json.tmp"} {
					os.Remove(filepath.Join(job, name))
				}
				os.Remove(job)
				os.Exit(9)
			}
		}
	}()
	if kind == "drive" {
		return googleRun(ctx, action, base, job, args)
	}
	fs.GetConfig(ctx).AskPassword = false
	configfile.Install()
	switch action {
	case "login":
		var clientID string
		if len(args) == 4 {
			clientID = args[3]
		}
		settings, e := authorize(ctx, kind, clientID, job, os.Stdin)
		if e != nil {
			return 3
		}
		if saveProfile(job, profile, settings) != nil {
			return 2
		}
		return 0
	case "read_profiles", "import":
		if len(args) < 4 {
			return 1
		}
		items, e := profiles(args[3], kind)
		if e != nil || len(items) == 0 {
			return 12
		}
		if action == "read_profiles" {
			names := make([]string, 0, len(items))
			for key := range items {
				names = append(names, key)
			}
			slices.Sort(names)
			if publish(job, "profiles.json", names) != nil {
				return 2
			}
		} else {
			if len(args) != 5 || items[args[4]] == nil {
				return 12
			}
			if saveProfile(job, profile, items[args[4]]) != nil {
				return 2
			}
		}
		return 0
	}
	if len(args) != 4 || !valid(args[3]) || (action != "list" && action != "get") {
		return 1
	}
	if !regular(profile) || config.SetConfigPath(profile) != nil || config.GetValue("library", "type") != kind {
		return 4
	}
	remote := strings.TrimPrefix(args[3], "/")
	f, e := fs.NewFs(ctx, "library:")
	if e != nil {
		return 4
	}
	if action == "list" {
		if remote == "" {
			result := map[string]string{}
			if userInfo := f.Features().UserInfo; userInfo != nil {
				lookup, cancel := context.WithTimeout(ctx, 6*time.Second)
				if info, e := userInfo(lookup); e == nil && info != nil {
					result = info
				}
				cancel()
			}
			if result["id"] == "" {
				key := config.GetValue("library", "clouddrive_account_key")
				if key == "" {
					key = rand.Text()
					_ = config.SetValueAndSave("library", "clouddrive_account_key", key)
				}
				result["id"] = key
			}
			_ = publish(job, "account.json", result)
		}
		files, e := f.List(ctx, remote)
		if e != nil {
			return 5
		}
		result := make([]entry, 0, len(files))
		for _, v := range files {
			_, dir := v.(fs.Directory)
			name := path.Base(v.Remote())
			if name == "" || name == "." || name == ".." || !valid("/"+name) || path.Join(remote, name) != v.Remote() {
				continue
			}
			result = append(result, entry{name, dir, v.Size(), v.ModTime(ctx).Unix()})
		}
		data, e := json.Marshal(result)
		if e != nil || os.WriteFile(filepath.Join(job, "list.json"), data, 0600) != nil {
			return 2
		}
		return 0
	}
	obj, e := f.NewObject(ctx, remote)
	if e != nil || obj.Size() <= 0 || obj.Size() > 1<<52 {
		return 6
	}
	reader, e := obj.Open(ctx)
	if e != nil {
		return 6
	}
	defer reader.Close()
	dest := filepath.Join(job, "book.part")
	file, e := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if e != nil {
		return 2
	}
	n, e := io.Copy(file, io.LimitReader(reader, obj.Size()+1))
	if file.Close() != nil || e != nil || n != obj.Size() {
		os.Remove(dest)
		return 6
	}
	return 0
}
func main() {
	syscall.Umask(0077)
	initAndroidEnv()
	null, e := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if e != nil {
		os.Exit(2)
	}
	for _, fd := range []int{1, 2} {
		if unix.Dup2(int(null.Fd()), fd) != nil {
			os.Exit(2)
		}
	}
	os.Exit(run(os.Args[1:]))
}
