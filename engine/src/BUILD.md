# Building the helpers

Use a disposable build directory with Go 1.26+. Start in a copy of this `src` directory. The helpers are separate pure-Go (`CGO_ENABLED=0`) executables that can be cross-compiled for any supported platform (`darwin`/`linux`, `amd64`/`arm64`/`arm`). The plugin calls them with literal arguments, never as a shell command. No account or login file is needed to build.

## Baidu client

The upstream archive is pinned to [qwerprog/pan-tools](https://github.com/qwerprog/pan-tools/tree/6489ff4d2eb320aa87909901277f2622647ffeac). Use the upstream go.mod and go.sum.

```sh
mkdir pan
curl -fLsS https://codeload.github.com/qwerprog/pan-tools/tar.gz/6489ff4d2eb320aa87909901277f2622647ffeac -o pan.tar.gz
echo '37a377cfcfcc904c4c6af814257fce9a97c92dcb9306390987ef7ff9d5380f60  pan.tar.gz' | shasum -a 256 -c -
tar -xzf pan.tar.gz -C pan --strip-components 1
mkdir -p pan/cmd/clouddrive
cp main.go main_test.go pan/cmd/clouddrive/
cd pan
patch -p1 < ../direct.patch
CGO_ENABLED=0 go test -trimpath -mod=readonly ./cmd/clouddrive
CGO_ENABLED=0 go build -trimpath -mod=readonly -ldflags='-s -w' -o ../clouddrive-pan ./cmd/clouddrive
cd ..
```

## Dropbox, Google Drive and OneDrive

Use the tagged rclone module and Go module checksum database for Dropbox and OneDrive. Google Drive uses the Drive v3 API directly. The local module replacement in drives/go.mod refers to a writable copy with reduced Dropbox permissions.

```sh
go mod download github.com/rclone/rclone@v1.76.1
cp -R "$(go env GOMODCACHE)/github.com/rclone/rclone@v1.76.1" rc-upstream
chmod -R u+w rc-upstream
cd rc-upstream
patch -p1 < ../drives/dropbox.patch
patch -p1 < ../drives/accounts.patch
cd ../drives
CGO_ENABLED=0 go test -mod=readonly -trimpath .
CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags='-s -w' -o ../clouddrive-drives .
cd ..
```

The tests cover OAuth authorization parameters, legacy config parsing, Google Drive pagination, media downloads and redirect handling with fixture responses.

Place the two executables in the plugin's `engine/` directory and retain execute permissions. Or run `./scripts/build-engine.sh <GOOS> <GOARCH> [GOARM]` directly to cross-compile for any supported platform.
