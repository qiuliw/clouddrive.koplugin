// SPDX-License-Identifier: Apache-2.0
package main

import (
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestPaths(t *testing.T) {
	for _, s := range []string{"/", "/Books/书.epub", "/《书》 $&' test.pdf"} {
		if !validPath(s) {
			t.Fatal(s)
		}
	}
	for _, s := range []string{"", "relative", "/./dir", "//abc", "/abc/..", "/abc\nfile", "/a\\b"} {
		if validPath(s) {
			t.Fatal(s)
		}
	}
}
func TestSize(t *testing.T) {
	dest := filepath.Join(t.TempDir(), "test")
	for _, s := range []string{"123", "12345", "1234"} {
		e := save(strings.NewReader(s), dest, 4)
		if len(s) == 4 && (e != nil || !regular(dest)) {
			t.Error("complete")
		}
		if len(s) != 4 && (e == nil || regular(dest)) {
			t.Error("left partial")
		}
	}
}
func TestHosts(t *testing.T) {
	for _, s := range []string{"https://pan.baidu.com.evil.invalid", "http://pan.baidu.com", "https://evil.invalid@pan.baidu.com", "https://pan.baidu.com:8080", "https://fakebaidu.com"} {
		u, _ := url.Parse(s)
		if allowed(u) {
			t.Fatal(s)
		}
	}
}

func TestUploadTarget(t *testing.T) {
	root := t.TempDir()
	book := filepath.Join(root, "阅读 01, 修订版.pdf")
	if err := os.WriteFile(book, []byte("book"), 0600); err != nil {
		t.Fatal(err)
	}
	target, size, ok := uploadTarget("/测试目录", book)
	if !ok || size != 4 || target != "/测试目录/阅读 01, 修订版.pdf" {
		t.Fatal(target, size, ok)
	}
	link := filepath.Join(root, "link.pdf")
	if err := os.Symlink(book, link); err != nil {
		t.Fatal(err)
	}
	for _, local := range []string{"relative.pdf", root, link, filepath.Join(root, "unknown.pdf")} {
		if _, _, ok := uploadTarget("/", local); ok {
			t.Fatal("accepted an invalid upload file")
		}
	}
	if _, _, ok := uploadTarget("/目录/..", book); ok {
		t.Fatal("accepted an invalid remote directory")
	}
	base := filepath.Join(root, ".clouddrive-baidu")
	if code := run([]string{"put", base, strings.Repeat("b", 32), "/", book}); code != 4 {
		t.Fatal("upload without a session returned", code)
	}
}

func TestIsolation(t *testing.T) {
	root := t.TempDir()
	base := filepath.Join(root, ".clouddrive-baidu")
	if e := os.Mkdir(base, 0700); e != nil {
		t.Fatal(e)
	}
	job := strings.Repeat("a", 32)
	if run([]string{"list", base, job, "/"}) != 4 {
		t.Error("credentials required")
	}
	if run([]string{"logout", root, job}) != 1 {
		t.Error("unsafe root")
	}
	if run([]string{"logout", base, "../../test"}) != 1 {
		t.Error("unsafe id")
	}
	if run([]string{"logout", base, job}) != 0 {
		t.Error("logout")
	}
}
