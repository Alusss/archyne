# Archyne Docker / 阿里云 ACR / CasaOS 部署指南

本文档描述如何把本 Fork（`Alusss/archyne`）构建成轻量静态镜像，通过阿里云容器镜像服务 ACR 个人版自动构建，并在 CasaOS 中运行。

## 1. 最终交付物

| 文件 | 作用 |
| --- | --- |
| `Dockerfile` | 多阶段构建：`node:22-alpine` 构建，`nginx:stable-alpine` 运行 |
| `.dockerignore` | 排除 `.git`、`node_modules`、构建产物、密钥文件等，缩小构建上下文 |
| `nginx.conf` | 静态站点、SPA fallback、缓存头、gzip、安全响应头 |
| `docker-compose.yml` | CasaOS / `docker compose` 直接部署，默认宿主机端口 `8080` |
| `vite.config.ts` | 增加 `ARCHYNE_BASE` 环境变量覆盖，Docker 构建时使用 `/`；默认仍为 `./`，不影响 Electron 与原行为 |

实际镜像信息：

- 镜像地址：`registry.cn-hangzhou.aliyuncs.com/vincas/archyne`
- 默认标签：`latest`
- 目标架构：`linux/amd64`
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
- **/assets 路径**：Docker 构建设置 `ARCHYNE_BASE=/`，让 `dist/index.html` 引用 `/assets/...`，从而深层 SPA fallback 路径也能加载资源。本地/Electron 构建仍使用默认的 `./`。

## 3. 本地构建与验证

```bash
# 构建（跳过 Electron/Playwright/CUDA 等不必要的大体积下载）
ELECTRON_SKIP_BINARY_DOWNLOAD=1 \
PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
ONNXRUNTIME_NODE_INSTALL=skip \
npm ci --no-audit --no-fund

# 模拟容器里的根路径构建
ARCHYNE_BASE=/ npm run build

# 检查产物
ls dist/
grep -o 'src="[^"]*assets/[^"]*"' dist/index.html | head
```

本地直接验证镜像（需要本机 Docker）：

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
docker exec archyne-local sh -c 'ls /usr/share/nginx/html | head'
```

说明：本仓库修改完成时，开发环境没有 Docker daemon，因此未在本机执行 `docker build`。已在本地实际完成：`npm ci`（跳过 Electron/Playwright/CUDA 下载）、`ARCHYNE_BASE=/ npm run build`（成功，产物位于 `dist/`）、使用 Nginx 1.26.3 对 `nginx.conf` 做 `-t` 语法检查，并对 `/`、`/view.html`、`/some/nested/route`、`/assets/not-found.js`、`/sw.js`、`/foo/bar/logo.svg`、gzip、缓存头做了 HTTP 验证。容器镜像实际构建与 ACR 首次构建验证请按第 10 节清单执行。

## 4. 阿里云 ACR 配置步骤（个人版）

当前仓库已经创建的信息：

- 地域：华东1（杭州）
- 命名空间：`vincas`
- 仓库名称：`archyne`
- 仓库类型：公开
- 公网地址：`registry.cn-hangzhou.aliyuncs.com/vincas/archyne`
- 代码仓库：`https://github.com/Alusss/archyne`

> 控制台菜单名称可能随版本略有差异，但核心路径是「个人版实例 → 代码源 / 镜像仓库管理 → 构建」。

### 4.1 绑定 GitHub（只绑定 Fork 仓库）

1. 登录阿里云容器镜像服务控制台，顶部选择 **华东1（杭州）**。
2. 左侧进入 **实例列表**，进入你的 **个人版实例**。
3. 左侧选择 **仓库管理 → 代码源**。
4. 找到 **GitHub**，点击 **绑定账号**。
5. 在 GitHub 页面登录 `Alusss` 账号，确认授权 `Authorize Aliyun Container Registry` / `AliyunDeveloper`。
6. 返回控制台看到 **已成功绑定 GitHub 账号**。
7. 确认后续选择的仓库是 `Alusss/archyne`，**不要选择上游官方仓库**（例如 `archyne/archyne`）。

Personal 版 GitHub 只支持 GitHub 个人账号 OAuth 授权；不需要在 GitHub 仓库里配置任何 Secrets，也不要创建 `.github/workflows`。

### 4.2 检查镜像仓库与代码源

1. 进入 **仓库管理 → 镜像仓库**，找到 `vincas/archyne`，点击 **管理**。
2. 左侧应能看到 **构建** 菜单；如果看不到，说明代码源绑定未成功，请回到 4.1 重新绑定或检查 GitHub OAuth 是否授权了该 Fork 仓库。
3. 代码源应为 `Alusss/archyne`，不要是上游仓库。

### 4.3 构建设置

进入 `archyne` 仓库管理页 → 左侧 **构建**：

- **代码变更自动构建镜像**：开启（ON）
- **海外机器构建**：建议开启（ON）。原因：代码源在 GitHub、基础镜像 `node:22-alpine` / `nginx:stable-alpine` 来自 Docker Hub、npm 依赖来自 `registry.npmjs.org`，都在中国内地以外；ACR 国内构建访问海外源可能失败或超时。官方文档也提示海外构建回传国内仓库偶发超时：如果开启后出现 push 超时，重试或临时关闭海外构建再试。
- **不使用缓存**：关闭（OFF），保留构建缓存以加快后续构建。

### 4.4 添加构建规则

在 **构建 → 构建规则设置** 点击 **添加规则**（已有规则则点击修改）：

| 配置项 | 值 |
| --- | --- |
| 类型 | Branch |
| Branch/Tag | `main` |
| 构建上下文目录 | `/` |
| Dockerfile 文件名 | `Dockerfile` |
| 镜像版本（Tag） | `latest` |

点击 **确定/保存**。

说明：

- `main` 是本仓库当前默认分支；如果 Fork 后改了默认分支，请改成实际分支名。
- 个人版官方文档中，构建规则只支持一个固定的「镜像版本」，并且没有企业版的 Commit ID、时间、增配多个 Tag、正则命名捕获等能力。
- 关于 `commit-short`：如果当前 ACR 个人版控制台的「镜像版本」面板里能看到 **Commit ID** 或 **新增配置**，可再加一个配置，使用 Commit ID（建议 7 位）生成 `commit-short`；如果只有固定 Tag 输入框（按目前官方个人版文档），则 ACR 个人版无法自动同时生成 `latest` 与 `commit-short`，只能保证 `latest` 自动更新。限制和替代方案见第 6 节。

### 4.5 触发首次构建并验证自动构建

1. 在 **构建** 页面点击规则右侧 **立即构建**，进入构建日志确认成功。
2. 到 **镜像版本** 页面，应能看到 `latest` 标签及镜像摘要（Digest）。
3. 验证自动触发：修改 Fork 仓库 `main` 分支任意文件并 push，几秒到几分钟内 ACR 应出现新的构建记录。
4. 用本地 Docker 拉取验证：

```bash
docker pull registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest
docker run --rm -d --name archyne-acr -p 8080:80 registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest
curl -I http://127.0.0.1:8080/
```

仓库是公开的，拉取不需要 `docker login`。写入/推送镜像时才需要登录：

```bash
docker login --username=<阿里云账号全名> registry.cn-hangzhou.aliyuncs.com
# 密码在 ACR 控制台「访问凭证」中设置/查看
```

不要在仓库、Compose 文件或 GitHub 中保存任何密码/Token。

### 4.6 关键限制（个人版 vs 企业版）

根据阿里云官方文档：

- **架构**：个人版构建规则只支持单架构，默认 `linux/amd64`；多架构构建（`linux/amd64` + `linux/arm64` 等）是企业版能力。本仓库不配置多架构，避免在个人版不可用。目标 CasaOS 服务器若为 `arm64`，需要改用本地 `buildx` 或升级企业版。
- **构建超时**：个人版单次构建超时为 30 分钟。
- **基础镜像**：个人版只支持免授权公开公网镜像、同地域同账号私有公网镜像；不支持跨地域私有镜像、VPC 镜像、第三方授权镜像。本 Dockerfile 只使用公开官方镜像，符合限制。
- **海外构建**：个人版支持「海外机器构建」开关；多架构、构建参数、企业级缓存等是企业版能力。
- **Webhook/触发器**：个人版支持触发器，但要求公网可访问的 HTTP/HTTPS 地址，标准证书，且构建/推送成功后触发。

## 5. CasaOS 部署

### 5.1 方式 A：CasaOS 图形界面导入

1. 打开 CasaOS → **Apps（应用）** → **Custom Install（自定义安装/手动安装）**。
2. 打开/粘贴仓库里的 `docker-compose.yml` 内容。
3. 确认镜像地址 `registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest`、容器名 `archyne`、端口映射 `8080:80`。
4. 点击安装。访问 `http://<CasaOS服务器IP>:8080`。

如果 `8080` 已被占用，把 `ports` 改为例如 `"18080:80"`（容器内部仍为 `80`，不要改）。

### 5.2 方式 B：SSH + Docker Compose

```bash
mkdir -p ~/archyne && cd ~/archyne
# 把 docker-compose.yml 放到此目录，或直接创建：
cat > docker-compose.yml <<'EOF'
services:
  archyne:
    image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest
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

如果修改了 ACR 命名空间/仓库名，只需替换 `docker-compose.yml` 中的 `image:` 地址，例如：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/<命名空间>/<仓库名>:latest
```

### 5.3 私有仓库登录

当前仓库类型是 **公开**，普通拉取不需要登录。如果以后改成私有：

```bash
docker login --username=<阿里云账号全名> registry.cn-hangzhou.aliyuncs.com
docker compose pull
docker compose up -d
```

登录信息保存在宿主机的 Docker 配置中，不要把密码写进 `docker-compose.yml`。CasaOS 图形界面部署私有仓库时，通常使用宿主机 Docker 已保存的凭证；若界面要求填写 Registry 凭证，请在 CasaOS 的仓库凭证设置中填写，或在 SSH 中用 `docker login` 后操作。

## 6. 镜像版本管理与限制

目标 Tag 规划：

- `latest`：默认部署/自动构建标签。
- `commit-short`：对应 Git 提交短哈希，便于追踪与回滚。

当前 ACR **个人版**能力限制：

- 构建规则文档只支持固定镜像版本（如 `latest`），没有企业版的 Commit ID 变量、时间变量、一个规则多个 Tag 或命名捕获。
- 每次成功构建都会覆盖 `latest`；构建失败不会推送新的 `latest`，ACR 仅在构建成功后更新镜像版本。
- 因此在个人版下优先保证 `latest` 自动更新。控制台若没有 Commit ID 选项，则无法通过 ACR 原生规则自动生成 `commit-short`，这是平台限制，不是 Dockerfile 配置问题。

可选补充方案（不依赖 GitHub Actions，也不需要自建 CI）：

1. **在 ACR 控制台如果能看到 Commit ID 选项**：为同一分支再加一个构建配置，Tag 使用 Commit ID（建议 7 位），即可同时得到 `latest` 和短哈希 Tag。
2. **手动补推 commit Tag（仅需要精确回滚时）**：在任意有 Docker 的机器上按当前提交构建并推送：

```bash
TAG=$(git rev-parse --short HEAD)
IMAGE=registry.cn-hangzhou.aliyuncs.com/vincas/archyne
docker build -t "$IMAGE:latest" -t "$IMAGE:$TAG" .
docker push "$IMAGE:latest"
docker push "$IMAGE:$TAG"
```

3. **用 Digest 追踪**：ACR 控制台镜像版本详情里的 `sha256:...` Digest 是不可变标识，可在 Compose 中临时使用 `image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne@sha256:<digest>` 固定到某次构建；但 Digest 需要从镜像版本详情复制，不像 Tag 直观。

不覆盖历史 Tag 的建议：不要把 `commit-short` 指向会移动的构建结果；如果使用手动方案，每次提交只推送自己的 commit Tag，不覆盖历史 Tag。`latest` 本身会移动，这是预期行为。

## 7. 自动更新机制（重要区分）

必须区分两个阶段：

1. **镜像自动构建**：`git push` 到 Fork `main` → ACR 自动构建 → 成功后推送新镜像 `latest`。
2. **CasaOS 容器更新**：ACR 中镜像更新 **不会** 自动替换已经运行的容器。即使 ACR 构建成功，CasaOS 里旧容器仍运行旧镜像，直到重新拉取并重建容器。

### 7.1 手动更新

```bash
cd ~/archyne   # docker-compose.yml 所在目录
docker compose pull archyne
docker compose up -d archyne
docker compose ps
```

或在 CasaOS 界面中对该 Compose 应用执行更新/重建（不同 CasaOS 版本入口名称可能不同）；SSH 命令是最通用可靠的方式。

### 7.2 ACR Webhook（触发器）通知镜像更新

ACR 个人版支持触发器：仓库 **管理 → 触发器 → 创建触发器**，选择 Tag 触发并勾选 `latest`，填写接收通知的 URL。成功后 ACR 会向该 URL 发送 JSON（包含 `push_data.tag`、`repository.repo_full_name` 等）的 POST 请求。

限制与用法：

- URL 必须是 ACR 能公网访问的 HTTP/HTTPS 地址，HTTPS 仅支持标准证书（不支持自签证书），端口有限制（通常 80/443 或指定允许端口）。
- 它只是一次 HTTP 回调，不会直接操作 CasaOS；需要一个接收端在收到回调后执行 `docker compose pull && docker compose up -d`，或转发到通知渠道（如 Bark/Telegram/邮件）。
- 如果 CasaOS 在家庭内网/没有公网 HTTPS，ACR 无法直接回调到 CasaOS；需要公网反代/隧道，且接收端能访问 Docker socket 或执行 Compose，安全风险与维护成本更高。
- 触发器只应在构建/推送成功后动作；如果接收端执行更新，建议校验来源/密钥并只接受 `latest`，避免公网任意触发重部署。

### 7.3 Watchtower 自动更新（定时轮询，不依赖 ACR Webhook）

Watchtower 可在 CasaOS 宿主机上定时检查 `latest` 对应镜像 Digest 是否变化，变化后拉取并重建容器。它不需要公网回调，适合内网 CasaOS。

`docker-compose.yml` 已给 `archyne` 加了 `com.centurylinklabs.watchtower.enable=true` 标签。可额外部署：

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
      WATCHTOWER_POLL_INTERVAL: "21600"   # 6 小时；可按需改为 86400
```

说明：

- `WATCHTOWER_LABEL_ENABLE=true` 只更新带上述标签的容器（即 `archyne`），不会碰其他 CasaOS 容器。
- 挂载 `/var/run/docker.sock` 等同于给容器较高宿主机权限，请仅在可信环境使用；建议使用标签白名单并定期更新 Watchtower 镜像。
- 当前 ACR 仓库公开，无需给 Watchtower 配置仓库密码；如果改为私有，需要额外挂载宿主机的 Docker 登录配置或配置 `REPO_USER` / `REPO_PASS`。
- 自动更新适合个人自用、无状态的本应用；如果希望每次升级先人工确认，使用 7.1 手动方式更稳。

### 7.4 推荐

- **最省心、适合内网 CasaOS**：ACR 自动构建 `latest` + Watchtower 标签白名单轮询（例如 6~24 小时）。
- **最稳定可控**：ACR 自动构建 + 手动 `docker compose pull && up -d`，更新前确认 ACR 构建成功。
- **ACR Webhook 直接联动 CasaOS**：仅在你有公网 HTTPS 回调接收端时使用；比 Watchtower 多了公网暴露和维护面，不推荐作为家庭内网首选。

## 8. 回滚历史版本

因为 `latest` 会被新构建覆盖：

1. **如果有 commit Tag**（控制台配置成功或手动推送过）：修改 `docker-compose.yml`：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne:<commit-short>
```

然后：

```bash
docker compose pull archyne
docker compose up -d archyne
```

2. **如果只有 `latest`**：在 ACR 镜像版本详情/构建记录中找到旧构建的 Digest，用不可变 Digest 临时回滚：

```yaml
image: registry.cn-hangzhou.aliyuncs.com/vincas/archyne@sha256:<旧digest>
```

再执行 pull/up。注意 ACR 个人版对旧镜像的保留受仓库清理策略/存储影响，建议重要节点手动推 commit Tag 留档。

3. 也可以在本地保留旧镜像并重新 tag（仅限本机已有旧镜像时）：

```bash
docker tag registry.cn-hangzhou.aliyuncs.com/vincas/archyne@sha256:<旧digest> \
  registry.cn-hangzhou.aliyuncs.com/vincas/archyne:rollback
# 修改 compose 使用 :rollback，或本地直接用该 tag 启动
```

回滚后记得把 `docker-compose.yml` 的 tag/digest 改回需要长期使用的版本，否则下次 Watchtower 仍会按 `latest` 更新。

## 9. 故障排查

- **ACR 构建日志里 npm ci 卡住/超时**：确认开启了「海外机器构建」；重试构建；保持「不使用缓存」关闭。
- **构建日志中 onnxruntime-node / Electron 下载失败或磁盘不足**：Dockerfile 已设置 `ONNXRUNTIME_NODE_INSTALL=skip`、`ELECTRON_SKIP_BINARY_DOWNLOAD=1`、`PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1`，确保这些环境变量未被 ACR 构建设置覆盖。
- **push 后没有触发自动构建**：检查仓库 **构建** 页「代码变更自动构建镜像」是否开启；规则分支是否精确为 `main`（区分大小写）；GitHub 绑定是否有权限；代码源是否指向 `Alusss/archyne` 而不是上游。
- **CasaOS 拉取失败**：确认仓库类型为公开；或先在宿主机 `docker login`；检查镜像地址完整拼写。
- **8080 端口占用**：修改 Compose 左侧宿主机端口，例如 `"18080:80"`。
- **刷新子路由 404**：确认使用的是本仓库的 `nginx.conf`，其中 `try_files $uri $uri/ /index.html;` 为 SPA fallback；`/assets/` 下不存在的文件按设计返回 404。
- **页面更新后仍是旧版**：检查浏览器/Service Worker 缓存；`sw.js` 已设置 no-store，若旧 PWA 仍缓存可在浏览器清除站点数据或强制刷新；容器重建前先确认已 `docker compose pull` 拉到新 Digest。
- **Nginx 配置检查**：`nginx.conf` 是 `conf.d` 片段（用了 `map` 和 `server`，需要 `http {}` 上下文），构建出镜像后可直接检查：

```bash
docker run --rm archyne:local nginx -t
```

## 10. 验收清单

- [ ] GitHub Fork `Alusss/archyne` 的 `main` 有更新时，ACR 自动构建触发并成功
- [ ] ACR 镜像版本出现新的 `latest` Digests
- [ ] `docker pull registry.cn-hangzhou.aliyuncs.com/vincas/archyne:latest` 成功
- [ ] 用该镜像启动后首页、`/view.html`、`/embed-demo.html` 正常访问
- [ ] 刷新 `/some/nested/route` 返回应用页面而非 404
- [ ] `/assets/not-found.js` 返回 404
- [ ] 容器内不存在 `node`、`npm`、TypeScript、Vite 和源码目录
- [ ] `docker-compose.yml` 可在 CasaOS Custom Install 或 `docker compose up -d` 启动
- [ ] 修改 Fork 代码并等待 ACR 构建后，手动或 Watchtower 更新可拉取新镜像
- [ ] 历史版本可通过 commit Tag 或 Digest 回滚
