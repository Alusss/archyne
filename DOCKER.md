# Archyne Docker / 阿里云 ACR / CasaOS 部署指南（ARM64 + GitHub Actions）

本文档描述如何把本 Fork（`Alusss/archyne`）构建成 `linux/arm64` 轻量静态镜像：GitHub Actions 在 ARM64 runner 上构建并推送到阿里云 ACR 个人版，CasaOS 通过 Docker Compose 部署。

## 1. 最终交付物

| 文件 | 作用 |
| --- | --- |
| `Dockerfile` | 多阶段构建：`node:22-alpine` 构建，`nginx:stable-alpine` 运行 |
| `.dockerignore` | 排除 `.git`、`node_modules`、构建产物、密钥文件等，缩小构建上下文 |
| `nginx.conf` | 静态站点、SPA fallback、缓存头、gzip、安全响应头 |
| `docker-compose.yml` | CasaOS / `docker compose` 直接部署，`platform: linux/arm64`，宿主机端口 `8080` |
| `.github/workflows/docker-acr.yml` | push `main` 或手动触发：GitHub ARM64 runner 构建并推送 ACR |
| `scripts/build-arm64.sh` | 本地/ARM 宿主机手动构建并推送的兜底脚本 |
| `vite.config.ts` | 增加 `ARCHYNE_BASE` 环境变量覆盖，Docker 构建时使用 `/`；默认仍为 `./`，不影响 Electron 与原行为 |

实际镜像信息：

- 镜像地址：`registry.cn-hangzhou.aliyuncs.com/vincas/archyne`
- 标签：`latest` 与 `commit-short`（7 位 Git 短哈希）
- 目标架构：`linux/arm64`
- 容器内部端口：`80`
- 运行阶段只包含 Nginx 与 `dist/` 静态文件，不包含 Node.js、npm、TypeScript、Vite 或源码

## 2. 项目分析结论（基于当前仓库源码）

- **纯静态前端**：`README.md`、`bin/serve.mjs` 与源码都表明没有后端服务。`npm run build` 的输出是 `dist/`，可直接由任何静态服务器托管。
- **官方生产构建命令**：`npm run build`，依次执行：
  1. `npm run typecheck`
  2. `vite build` → `dist/`
  3. `npm run build:host` → `dist-host/`
  4. `npm run build:mcp` → `dist-mcp/`
  Docker 运行阶段只复制 `dist/`；`dist-host`、`dist-mcp` 是桌面端/MCP 用的，不需要进入镜像。
- **产物目录**：`dist/`。包含 `index.html`、`view.html`、`embed-demo.html`、`sw.js`、`manifest.webmanifest`、`assets/` 等。
- **路由**：没有 React Router、没有 `history.pushState` 路径路由。分享链接使用 hash（`#pako:...`）和查询参数（`?embed=1`、`?code=...`）；只读视图是独立页面 `/view.html`。`nginx.conf` 仍提供 SPA fallback：未知路径返回 `index.html`，并让 `assets/` 缺失文件返回真实 404。
- **动态功能**：AI 生成（浏览器内本地模型/可选本地模型服务）、文件打开与保存（File System Access API / 下载回退）、PWA 离线缓存都在浏览器端完成，不需要额外后端容器或数据库。
- **运行时依赖**：无。Nginx 只需提供静态文件。
- **ARM64 兼容性**：两个基础镜像均支持 `linux/arm64`；锁文件中包含 `@rolldown/binding-linux-arm64-musl`、`@esbuild/linux-arm64`、`lightningcss-linux-arm64-musl` 等 ARM64 原生依赖。Dockerfile 构建阶段已跳过 Electron/Playwright/CUDA 等不必要下载。
- **/assets 路径**：Docker 构建设置 `ARCHYNE_BASE=/`，让 `dist/index.html` 引用 `/assets/...`，从而深层 SPA fallback 路径也能加载资源。本地/Electron 构建仍使用默认的 `./`。

## 3. GitHub Actions 自动构建与推送（主方案）

工作流：`.github/workflows/docker-acr.yml`

触发条件：

- push 到 `main`
- 手动运行 `workflow_dispatch`

流程：

1. 检出 Fork 仓库代码。
2. 在 `ubuntu-24.04-arm`（GitHub 托管 ARM64 runner）上运行。
3. 校验 Environment secrets，登录 `registry.cn-hangzhou.aliyuncs.com`。
4. 用 Buildx 构建 `linux/arm64` 镜像（原生 ARM 构建，不需要 QEMU）。
5. 推送两个标签：
   - `registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest`
   - `registry.cn-hangzhou.aliyuncs.com/vincas/archyne:<commit-short>`（7 位短哈希）
6. 镜像带 OCI label：source、revision（完整 commit SHA）、version（短哈希）。

### 3.1 GitHub 配置要求

仓库 **Settings → Environments** 已配置：

- Environment 名称：`阿里云ACR`
- Environment secrets：`AK`、`SK`

`AK` / `SK` 必须是 **ACR 镜像仓库登录凭证**：

- `AK` = 阿里云账号全名，例如 `caoh*****@163.com`
- `SK` = ACR 控制台 **访问凭证** 中设置的镜像仓库密码

可选替代名称：工作流同时支持 `ACR_USERNAME` / `ACR_PASSWORD`，存在时优先于 `AK` / `SK`。

> **注意**：不要把阿里云 AccessKey ID（通常以 `LTAI` 开头）/ AccessKey Secret 当作 `AK` / `SK`。ACR 个人版不提供 OpenAPI，`docker login` 需要的是账号全名 + ACR 镜像仓库密码。工作流里已加入检查：如果 `AK` 以 `LTAI` 开头，会直接报错并停止，不会把 AccessKey 发给 registry。

不需要配置 Docker Hub 账号，也不需要把密码提交到仓库。

### 3.2 必须关闭 ACR 个人版自动构建

ACR 个人版的「代码变更自动构建镜像」只能产出 `linux/amd64`。如果它仍开启，push `main` 时会同时触发 GitHub Actions 和 ACR 构建，ACR 可能用 amd64 覆盖 `latest`；即使本次没覆盖，下一次 push 也会发生。

请在阿里云控制台完成：

1. 进入 **容器镜像服务 ACR → 实例列表 → 个人版实例（华东1 杭州）**。
2. **仓库管理 → 镜像仓库 → `vincas/archyne` → 管理**。
3. 进入 **构建**，关闭 **代码变更自动构建镜像**；或者删除/停用该构建规则。
4. ACR 只承担镜像仓库职责，构建交给 GitHub Actions。

### 3.3 验证构建与镜像架构

1. 查看 GitHub 仓库 **Actions → Build ARM64 image for ACR** 的最新运行日志，确认 push 成功。
2. 在任意有 Docker 的机器检查镜像架构：

```bash
docker manifest inspect registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest | grep architecture
# 期望看到: "architecture": "arm64"
```

或在 ARM 宿主机：

```bash
docker pull registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest
docker image inspect registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest --format '{{.Architecture}} {{.Os}}'
# 期望: arm64 linux
```

## 4. 本地构建与验证

开发机/CI 构建前可跳过不必要的大体积下载：

```bash
ELECTRON_SKIP_BINARY_DOWNLOAD=1 \
PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
ONNXRUNTIME_NODE_INSTALL=skip \
npm ci --no-audit --no-fund

# 模拟容器里的根路径构建
ARCHYNE_BASE=/ npm run build

git diff --check
```

本地 Docker 验证镜像（在有 Docker 的机器）：

```bash
docker build -t archyne:local .
docker run --rm -d --name archyne-local -p 8080:80 archyne:local

curl -I http://127.0.0.1:8080/
curl -I http://127.0.0.1:8080/view.html
curl -I http://127.0.0.1:8080/embed-demo.html
curl -I http://127.0.0.1:8080/some/nested/route   # 200 + index.html
curl -I http://127.0.0.1:8080/assets/not-found.js  # 404

# 确认运行镜像中没有 Node / npm
docker exec archyne-local sh -c 'command -v node || echo no-node; command -v npm || echo no-npm'
```

说明：本仓库修改完成时，开发环境没有 Docker daemon，因此未在本机执行 `docker build`。已在本地实际完成：`npm ci`（跳过 Electron/Playwright/CUDA 下载）、`ARCHYNE_BASE=/ npm run build`（成功，产物位于 `dist/`）、使用 Nginx 1.26.3 对 `nginx.conf` 做 `-t` 语法检查，并对 `/`、`/view.html`、`/some/nested/route`、`/assets/not-found.js`、`/sw.js`、`/foo/bar/logo.svg`、gzip、缓存头做了 HTTP 验证。实际 ARM64 镜像构建由 GitHub Actions 执行。

## 5. 本地兜底构建（可选，不依赖 GitHub Actions）

如果 GitHub Actions 不可用，或想直接在 ARM 宿主机上构建，可使用脚本：

```bash
docker login --username=<阿里云账号全名> registry.cn-hangzhou.aliyuncs.com
./scripts/build-arm64.sh
```

脚本会：

- 构建 `linux/arm64` 镜像
- 推送 `latest` 和当前 Git 提交的 7 位短哈希 Tag
- 给镜像加 OCI source / revision / version label

可用环境变量覆盖：

```bash
ACR_IMAGE=registry.cn-hangzhou.aliyuncs.com/vincas/archyne \
TARGET_PLATFORM=linux/arm64 \
NODE_IMAGE=node:22-alpine \
NGINX_IMAGE=nginx:stable-alpine \
./scripts/build-arm64.sh
```

在 ARM 宿主机上构建是原生执行；如果在 amd64 机器上跨架构构建，需要 Docker buildx + QEMU，速度较慢。

## 6. CasaOS 部署

### 6.1 方式 A：CasaOS 图形界面导入

1. 打开 CasaOS → **Apps（应用）** → **Custom Install（自定义安装/手动安装）**。
2. 打开/粘贴仓库里的 `docker-compose.yml` 内容。
3. 确认：
   - 镜像地址 `registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest`
   - `platform: linux/arm64`
   - 容器名 `archyne`
   - 端口映射 `8080:80`
4. 点击安装。访问 `http://<CasaOS服务器IP>:8080`。

如果 `8080` 已被占用，把 `ports` 改为例如 `"18080:80"`（容器内部仍为 `80`，不要改）。

### 6.2 方式 B：SSH + Docker Compose

```bash
mkdir -p ~/archyne && cd ~/archyne
cat > docker-compose.yml <<'EOF'
services:
  archyne:
    image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest
    platform: linux/arm64
    container_name: archyne
    restart: unless-stopped
    ports:
      - "8080:80"
    labels:
      com.centurylinklabs.watchtower.enable: "true"
EOF

docker compose pull
docker compose up -d
docker compose ps
curl -I http://127.0.0.1:8080/
```

如果修改了 ACR 命名空间/仓库名，只需替换 `image:` 地址，例如：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/<命名空间>/<仓库名>:latest
```

### 6.3 私有仓库登录

当前仓库类型是 **公开**，普通拉取不需要登录。如果以后改成私有：

```bash
docker login --username=<阿里云账号全名> registry.cn-hangzhou.aliyuncs.com
docker compose pull
docker compose up -d
```

登录信息保存在宿主机 Docker 配置中，不要把密码写进 `docker-compose.yml`。

## 7. 镜像版本管理

- `latest`：默认部署标签，每次成功构建 `main` 更新。
- `commit-short`：每次成功构建自动推送的 7 位 Git 短哈希标签，历史 Tag 不会被覆盖，用于精确追踪和回滚。
- 构建失败不会执行 push，因此不会把失败镜像发布为 `latest`。
- 工作流带 `concurrency`，同一分支新的 push 会取消尚未完成的旧构建，避免旧提交最后覆盖 `latest`。
- 同一提交重复构建会覆盖该提交自己的 `commit-short`（内容相同），不同提交的短哈希 Tag 互不影响。

ACR 个人版自身不支持多架构构建，但允许接收 GitHub Actions 从外部推送的 ARM64 镜像；本方案只构建 `linux/arm64`，与 ARM CasaOS 匹配。如果未来需要同时支持 amd64 + arm64，可再增加 x64 runner/matrix 并合并 manifest（建议单独验证 ACR 个人版对 manifest list 的兼容性）。

## 8. 镜像构建与容器更新（必须区分）

1. **镜像构建**：push `main` → GitHub Actions 构建 → 推送 ACR `latest` 和 `commit-short`。
2. **容器更新**：ACR 镜像更新 **不会** 自动替换 CasaOS 中已经运行的容器，需要重新拉取并重建容器。

### 8.1 手动更新

```bash
cd ~/archyne
docker compose pull archyne
docker compose up -d archyne
docker compose ps
```

或在 CasaOS 界面中对该 Compose 应用执行更新/重建（不同 CasaOS 版本入口名称可能不同）；SSH 命令最通用可靠。

### 8.2 Watchtower 自动更新（推荐用于长期运行）

Watchtower 定时检查 `latest` 对应 Digest 是否变化，变化后拉取并重建容器。适合内网 CasaOS，不需要公网回调。

`docker-compose.yml` 已给 `archyne` 加了 `com.centurylinklabs.watchtower.enable=true` 标签，可额外部署：

```yaml
services:
  watchtower:
    image: containrrr/watchtower:latest
    container_name: watchtower-archyne
    restart: unless-stopped
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
    environment:
      TZ: Asia/Shanghai
      WATCHTOWER_LABEL_ENABLE: "true"
      WATCHTOWER_CLEANUP: "true"
      WATCHTOWER_POLL_INTERVAL: "21600"   # 6 小时；可改为 86400
```

说明：

- `WATCHTOWER_LABEL_ENABLE=true` 只更新带标签的 `archyne` 容器，不会动其他 CasaOS 容器。
- 挂载 `/var/run/docker.sock` 权限较高，仅在可信环境使用。
- 当前 ACR 仓库公开，无需给 Watchtower 配仓库密码；若改为私有，需要挂载宿主机 Docker 登录配置或配置 `REPO_USER` / `REPO_PASS`。
- 如果希望每次升级先人工确认，使用 8.1 手动更新更稳。

### 8.3 ACR Webhook

本方案不依赖 ACR Webhook：构建由 GitHub Actions 触发，ACR 只作为 Registry。ACR Webhook 需要公网可访问的 HTTPS 回调接收端，家庭内网 CasaOS 还需公网反代/隧道；Watchtower 轮询或手动更新更适合长期稳定运行。

## 9. 回滚历史版本

每次成功构建都会推送 `commit-short` Tag，回滚时把 `docker-compose.yml` 的镜像 Tag 改为目标提交：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne:<commit-short>
```

然后：

```bash
docker compose pull archyne
docker compose up -d archyne
```

也可以用不可变 Digest 回滚：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne@sha256:<digest>
```

从 GitHub Actions 日志或 ACR 镜像版本详情可以找到对应 Digest。回滚验证后，如果还要继续跟随自动更新，记得把 `image:` 改回 `:latest`。

## 10. 故障排查

- **Actions 报 Missing ACR credentials**：确认仓库 Settings → Environments 中环境名称确实是 `阿里云ACR`，并且 secrets 在该 Environment 下（不是 Repository secrets）；名称是 `AK` / `SK` 或 `ACR_USERNAME` / `ACR_PASSWORD`。
- **Actions 报 AK looks like AccessKey ID (LTAI...)**：`AK` 填成了阿里云 AccessKey ID；请把 `AK` 改为阿里云账号全名，把 `SK` 改为 ACR「访问凭证」密码。
- **ACR 登录 401/403**：确认密码是 ACR 控制台设置的镜像仓库密码（不是阿里云登录密码），必要时在 ACR 访问凭证页重置后再更新 `SK`。
- **push 后 `latest` 变成 amd64**：检查 ACR 个人版「代码变更自动构建镜像」是否仍开启，关闭/删除该构建规则后重新运行 GitHub Actions。
- **`ubuntu-24.04-arm` 不可用**：确认仓库为公开仓库且 Actions 已启用；如果 runner 排队/不可用，可临时改用 `ubuntu-latest` + `docker/setup-qemu-action` 交叉构建，或使用本地 `scripts/build-arm64.sh`。
- **CasaOS 拉取报 no matching manifest**：说明镜像仍是 amd64；用 `docker manifest inspect ...:latest | grep architecture` 确认是 `arm64`，并确认 compose 有 `platform: linux/arm64`。
- **容器启动报 exec format error**：镜像架构与宿主机不匹配；再次确认 ACR `latest` 是 arm64，并删除旧容器后重新 `docker compose pull && up -d`。
- **8080 端口占用**：修改 Compose 左侧宿主机端口，例如 `"18080:80"`。
- **ARM 机器构建很慢或内存不足**：优先用 GitHub Actions 的 ARM64 runner；本地构建时确认有足够内存/swap。
- **刷新子路由 404**：确认 `nginx.conf` 中 `try_files $uri $uri/ /index.html;` 生效；`/assets/` 下不存在的文件按设计返回 404。
- **页面更新后仍是旧版**：检查浏览器/Service Worker 缓存；`sw.js` 已设置 no-store，可在浏览器清除站点数据或强制刷新；容器侧先确认已 `docker compose pull` 拉到新 Digest。
- **Nginx 配置检查**：构建镜像后可运行：

```bash
docker run --rm archyne:local nginx -t
```

## 11. 验收清单

- [ ] GitHub 仓库 Settings → Environments 存在 `阿里云ACR`，secrets 为 ACR 用户名/密码（不是 AccessKey）
- [ ] ACR 个人版「代码变更自动构建镜像」已关闭
- [ ] push `main` 后 GitHub Actions `Build ARM64 image for ACR` 成功
- [ ] ACR 镜像版本出现新的 `latest` 与 `commit-short`，架构为 `arm64`
- [ ] `docker pull registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest` 在 ARM 宿主机成功
- [ ] CasaOS 用 `docker-compose.yml` 部署成功，访问首页、`/view.html`、`/embed-demo.html`
- [ ] 刷新 `/some/nested/route` 返回应用页面而非 404
- [ ] `/assets/not-found.js` 返回 404
- [ ] 容器内不存在 `node`、`npm`、TypeScript、Vite 和源码目录
- [ ] 手动或 Watchtower 更新可拉取新镜像
- [ ] 历史版本可通过 `commit-short` Tag 或 Digest 回滚
