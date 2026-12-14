# NextGate 预编译二进制 feed（不含源码）

**私有仓开发 → 本仓发布**。本仓只含 package Makefile + 文本层（配置/init/页面），
**不含明文特征库**（特征库只随 Release 里的 `nextgate-data.ngx` 走）；构建时从本仓
Release 下载预编译 `bin.tar.gz`。

## 两种用法

### 1) 编进固件（=y / =m）

```sh
echo "src-git nextgate https://github.com/ziguayungui/nextgate-packages.git;main" >> feeds.conf
./scripts/feeds update nextgate && ./scripts/feeds install -a -p nextgate
make menuconfig   # Network → nextgate-core / nextgate-tools; LuCI → 3. Applications
```

### 2) 装到已发布固件（apk 仓库）

```sh
wget -O /etc/apk/keys/nextgate.pem https://github.com/ziguayungui/nextgate-packages/releases/download/v0.1.1-r4/public-key.pem
echo "https://github.com/ziguayungui/nextgate-packages/releases/download/v0.1.1-r4/packages.adb" > /etc/apk/repositories.d/nextgate.list
apk update && apk add nextgate-core nextgate-tools luci-app-nextgate
```

## 版本 / 支持范围
- 版本：**0.1.1-r4**（对应 NextGate 同一版本）
- 发行线：OpenWrt 25.12 / x86_64 musl（二进制由该线 SDK 编译）
- 我们不发布 kmod；`kmod-sched-*` 等由你的源码树按你的内核编译

## 目录
```
nextgate-core/     Makefile + files/(etc/config, init.d, uci-defaults…)
nextgate-tools/    Makefile + files/(CLI 脚本, cgi, init)
luci-app-nextgate/ Makefile + files/(luci js/json)
release/           apk + packages.adb + 公钥 + binaries/（发布附件，供 gh release）
```
