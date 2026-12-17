# .github

组织级公共 GitHub Actions 模板仓库：集中维护可复用工作流（Reusable Workflows）与配套脚本，业务仓库只写几十行 YAML 就能接入统一的发版与 PR 门禁。

> 本仓库是 **Public**。这里只放通用逻辑；域名、镜像名、部署目录、主机地址、Webhook 等一律由调用方通过 `inputs` / `secrets` 传入，**不要提交任何密钥、IP、内部域名或业务配置**。

| 工作流 | 用途 |
| --- | --- |
| [`reusable-cloudflare-worker-release.yml`](.github/workflows/reusable-cloudflare-worker-release.yml) | Cloudflare Worker 发版：Release Gate → 安装/类型检查/测试/构建 → 可选 D1 迁移 → `wrangler deploy` → 线上验收 → 飞书终态卡片 |
| [`reusable-docker-ssh-release.yml`](.github/workflows/reusable-docker-ssh-release.yml) | 容器服务发版：Release Gate → 安装/检查/构建 → buildx 推送 GHCR → SSH 上机 `docker compose pull && up -d` → 健康/版本验收 → 飞书终态卡片 |
| [`reusable-pages-ci.yml`](.github/workflows/reusable-pages-ci.yml) | 轻量站点（Cloudflare Pages 等）的 PR / main 构建门禁 |
| [`scripts/sync-repo-secrets.sh`](scripts/sync-repo-secrets.sh) | 把同一个 Secret 批量写入多个仓库 |

## 发版流程共性

两个发版工作流的触发、门禁与通知完全一致：

1. **Tag 解析**：`tag` 入参优先，留空则取触发事件的 tag。调用方一般写 `tag: ${{ inputs.tag || github.ref_name }}`，同时支持 tag 推送与 `workflow_dispatch` 手动重发。
2. **Release Gate**（任一不满足即拦截）：
   - Tag 匹配 `tag_pattern`（默认 `vX.Y.Z`）；
   - Tag 指向的提交就是本次检出的提交，且属于 `origin/<main_branch>`，禁止从特性分支发版；
   - `require_ci_success` 为 true 时，查询该提交在主干上由 `push` 触发的全部 Actions 运行（每个工作流取最新一次）：有失败即拦截，仍在运行则每 30 秒重查，最多等 `ci_wait_minutes`。没有任何 push CI 记录时只告警、不拦截。本次发版运行和历史发版运行不在统计范围内；
   - 最后执行仓库自定义的 `gate_command`（如配置合规检查）。
3. **版本注入**：构建命令可读到 `TAG`（如 `v0.12.1`）、`APP_VERSION`（默认去掉 `v`，`app_version_with_v: true` 时保留）、`APP_COMMIT`（7 位短 SHA）、`APP_BUILT_AT`（UTC ISO 时间）、`REQUIRE_RELEASE_VERSION=1`。
4. **飞书终态卡片**：无论成功、失败还是取消，只在收尾发一张交互卡片。成功为绿色，失败为红色并在标题标出第一个失败的阶段，取消为灰色。卡片包含 annotated tag 的发版说明和发版人，按 `feat` / `fix` / `perf` / 杂项分组的 changelog（基于上一个 `v*` tag 计算），贡献者、版本区间、耗时、验收结果，以及「查看发布 / 访问站点 / 查看变更」按钮。没配 Webhook、开关关闭或发送失败都只告警，不影响发布结果。
   - 开关：`feishu_notify` 入参 → 仓库变量 `FEISHU_RELEASE_NOTIFY` → 默认 `true`；值为 `false` / `0` / `off` / `no` 时不发。
   - 加签：配置 `FEISHU_RELEASE_SECRET` 后自动附带 `timestamp` 与 `sign`。

打 tag 请用 annotated tag，卡片才有发版说明和发版人：

```bash
git tag -a v0.12.1 -m "v0.12.1：本次发版说明" && git push origin v0.12.1
```

### 调用方权限

可复用工作流拿到的 `GITHUB_TOKEN` 权限不能超过调用方授予的范围，调用方必须显式声明：

| 工作流 | 需要的 `permissions` |
| --- | --- |
| Worker 发版 | `contents: read`、`actions: read`（CI 状态校验） |
| 容器发版 | `contents: read`、`actions: read`、`packages: write`（推送 GHCR） |
| Pages CI | `contents: read` |

## 调用示例

建议先引用 `@main`，本仓库发布 `v1` 后改成 `@v1` 锁定版本。

### Cloudflare Worker 仓库

`.github/workflows/release.yml`：

```yaml
name: Release
on:
  push:
    tags: ["v*"]
  workflow_dispatch:
    inputs:
      tag: { description: 要发布的版本 Tag（如 v0.12.1）, required: true, type: string }
      apply_migrations: { description: 部署前执行远端 D1 迁移, type: boolean, default: true }
permissions:
  contents: read
  actions: read
jobs:
  release:
    uses: Synflux-AI/.github/.github/workflows/reusable-cloudflare-worker-release.yml@main
    with:
      tag: ${{ inputs.tag || github.ref_name }}
      product_name: MyWorker
      site_url: https://app.example.com
      build_command: bun run build
      apply_migrations: ${{ github.event_name != 'workflow_dispatch' || inputs.apply_migrations }}
      d1_database: my-database
    secrets: inherit
```

### 容器仓库

`.github/workflows/release.yml`（部署机上的 `/opt/my-service/docker-compose.yml` 用 `image: ${IMAGE}:${IMAGE_TAG}` 引用镜像）：

```yaml
name: Release
on:
  push:
    tags: ["v*"]
  workflow_dispatch:
    inputs:
      tag: { description: 要发布的版本 Tag（如 v0.4.2）, required: true, type: string }
permissions:
  contents: read
  actions: read
  packages: write
jobs:
  release:
    uses: Synflux-AI/.github/.github/workflows/reusable-docker-ssh-release.yml@main
    with:
      tag: ${{ inputs.tag || github.ref_name }}
      product_name: MyService
      build_command: bun run build:web
      deploy_dir: /opt/my-service
      container_name: my-service
      health_check_command: docker exec my-service wget -qO- http://localhost:3000/health
      site_url: https://service.example.com
      version_path: /version.json
    secrets: inherit
```

想让每次发版都重写 compose 文件（与镜像 tag 一起钉死），可以把整份 compose 写进 `compose_content`。其中的 `${IMAGE}`、`${IMAGE_TAG}` 会在部署机上替换成本次镜像，敏感配置放部署机的 `.env`，通过 `env_file` 引用：

```yaml
      compose_content: |
        services:
          my-service:
            image: ${IMAGE}:${IMAGE_TAG}
            container_name: my-service
            restart: unless-stopped
            ports: ["127.0.0.1:3000:3000"]
            env_file: [.env]
```

### 官网 / Pages 站点 PR 门禁

`.github/workflows/ci.yml`：

```yaml
name: CI
on:
  pull_request:
  push:
    branches: [main]
concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true
permissions:
  contents: read
jobs:
  ci:
    uses: Synflux-AI/.github/.github/workflows/reusable-pages-ci.yml@main
    with:
      commands: |
        bun run lint
        bun run build
```

### 自托管 Runner

三个可复用工作流均支持通过 `runs_on` 切换到自托管 Runner（默认 `ubuntu-latest`），可传单个标签或 JSON 数组：`runs_on: self-hosted` 或 `runs_on: '["self-hosted","linux","x64"]'`。

- Worker 发版 / 容器发版：Runner 需预装 `git`、`curl`、`jq`、`openssl` 和 `gh`（容器发版还需 `docker`）；Worker 发版会自动通过 `setup-node` / `setup-bun` 安装 Node.js 与 Bun。
- Pages CI：Runner 需预装 `git`（`setup-node` 与 `setup-bun` 会自动安装 Node.js 与 Bun）。

## 参数

### Secrets

调用方可以用 `secrets: inherit` 继承全部 Secrets，也可以按名字逐个传入。

| Secret | Worker | 容器 | 说明 |
| --- | :-: | :-: | --- |
| `CLOUDFLARE_API_TOKEN` | ✅ | | Workers 部署与 D1 迁移权限 |
| `CLOUDFLARE_ACCOUNT_ID` | ✅ | | Cloudflare 账号 ID |
| `SSH_HOST` | | ✅ | 部署机地址 |
| `SSH_USER` | | ✅ | 部署机用户（需能执行 `docker`） |
| `SSH_KEY` | | ✅ | 部署用 SSH 私钥 |
| `SSH_PORT` | | 可选 | 默认 `22` |
| `SSH_FINGERPRINT` | | 推荐 | 部署机 SSH 主机公钥的 SHA256 指纹，配置后校验主机身份、防中间人（`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` 查看） |
| `FEISHU_RELEASE_WEBHOOK` | 可选 | 可选 | 飞书自定义机器人 Webhook；不配则只在日志打印卡片预览 |
| `FEISHU_RELEASE_SECRET` | 可选 | 可选 | 飞书机器人加签密钥 |

GHCR 推送和部署机拉取镜像都用本次运行的 `GITHUB_TOKEN`，不需要额外的 Secret。部署机拉完镜像会立即 `docker logout ghcr.io`，不留凭据。

### reusable-cloudflare-worker-release.yml

| 参数 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `tag` | string | 空 | 要发布的 Tag；留空时取触发事件的 tag（github.ref_name） |
| `tag_pattern` | string | `^v[0-9]+\.[0-9]+\.[0-9]+$` | Tag 必须匹配的正则（bash ERE） |
| `main_branch` | string | `main` | Tag 必须属于的主干分支 |
| `require_ci_success` | boolean | `true` | 要求该提交在主干分支上的 push CI 全部成功（需要调用方授予 actions:read） |
| `ci_wait_minutes` | number | `15` | CI 仍在运行时最多等待的分钟数 |
| `gate_command` | string | 空 | 仓库自定义门禁命令，内置门禁通过后、安装依赖前执行（可用 $TAG） |
| `runs_on` | string | `ubuntu-latest` | Runner 标签；可填单个标签或 JSON 数组（如 `["self-hosted","linux"]`） |
| `node_version` | string | `24` | Node.js 版本（如 24、22.x）；留空则跳过 setup-node（自托管 Runner 未预装 Node 时 wrangler / vue-tsc 等需要） |
| `bun_version` | string | `latest` | Bun 版本（latest、1.x、1.2.3 等） |
| `bun_version_file` | string | 空 | 从文件读取 Bun 版本（如 package.json、.bun-version）；填写后忽略 bun_version |
| `install_command` | string | `bun install --frozen-lockfile` | 安装依赖命令 |
| `typecheck_command` | string | `bun run typecheck` | 类型检查命令；留空跳过 |
| `test_command` | string | `bun test` | 单元测试命令；留空跳过 |
| `build_command` | string | 空 | 构建与版本产物校验命令；留空跳过（可用 $TAG $APP_VERSION $APP_COMMIT $APP_BUILT_AT） |
| `app_version_with_v` | boolean | `false` | APP_VERSION 是否保留 v 前缀（true → v0.12.1，false → 0.12.1） |
| `inject_version_vars` | boolean | `false` | wrangler deploy 时以 --var 注入 APP_VERSION、APP_COMMIT、APP_BUILT_AT |
| `wrangler_args` | string | 空 | 追加给 wrangler deploy 与 d1 migrations apply 的参数（如 --env production --config wrangler.prod.jsonc） |
| `apply_migrations` | boolean | `false` | 部署前执行远端 D1 迁移 |
| `d1_database` | string | 空 | D1 数据库名或 binding（apply_migrations 为 true 时必填） |
| `site_url` | string | 空 | 线上站点根地址；留空则跳过线上验收，卡片也不显示「访问站点」 |
| `version_path` | string | `/version.json` | 版本接口路径，返回 JSON 且 .version 等于 Tag；留空跳过版本校验 |
| `health_paths` | string | 空 | 额外的健康检查路径，每行一个，要求 HTTP 200 |
| `verify_attempts` | number | `20` | 线上验收最多重试次数（每次间隔 3 秒） |
| `product_name` | string | 空 | 飞书卡片标题里的产品名；留空取仓库名 |
| `environment_label` | string | `生产环境` | 飞书卡片「环境」一栏 |
| `feishu_notify` | string | 空 | 覆盖飞书通知开关（true/false）；留空读仓库变量 FEISHU_RELEASE_NOTIFY，再留空视为 true |

### reusable-docker-ssh-release.yml

| 参数 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `tag` | string | 空 | 要发布的 Tag；留空时取触发事件的 tag（github.ref_name） |
| `tag_pattern` | string | `^v[0-9]+\.[0-9]+\.[0-9]+$` | Tag 必须匹配的正则（bash ERE） |
| `main_branch` | string | `main` | Tag 必须属于的主干分支 |
| `require_ci_success` | boolean | `true` | 要求该提交在主干分支上的 push CI 全部成功（需要调用方授予 actions:read） |
| `ci_wait_minutes` | number | `15` | CI 仍在运行时最多等待的分钟数 |
| `gate_command` | string | 空 | 仓库自定义门禁命令，内置门禁通过后、安装依赖前执行（可用 $TAG） |
| `runs_on` | string | `ubuntu-latest` | Runner 标签；可填单个标签或 JSON 数组（如 `["self-hosted","linux"]`） |
| `setup_bun` | boolean | `true` | 是否安装 Bun（非 Bun 项目可关） |
| `bun_version` | string | `latest` | Bun 版本（latest、1.x、1.2.3 等） |
| `bun_version_file` | string | 空 | 从文件读取 Bun 版本（如 package.json、.bun-version）；填写后忽略 bun_version |
| `install_command` | string | `bun install --frozen-lockfile` | 安装依赖命令；留空跳过 |
| `typecheck_command` | string | 空 | 类型检查命令；留空跳过 |
| `test_command` | string | `bun test` | 单元测试命令；留空跳过 |
| `build_command` | string | 空 | 镜像构建前的构建与版本产物校验命令；留空跳过（可用 $TAG $APP_VERSION $APP_COMMIT） |
| `app_version_with_v` | boolean | `false` | APP_VERSION 是否保留 v 前缀（true → v0.12.1，false → 0.12.1） |
| `image` | string | 空 | 镜像名（不含 tag）；留空为 `ghcr.io/<owner>/<repo>`（自动转小写） |
| `docker_context` | string | `.` | docker build 上下文 |
| `dockerfile` | string | 空 | Dockerfile 路径；留空用 `<context>/Dockerfile` |
| `platforms` | string | 空 | 目标平台（如 linux/amd64,linux/arm64）；留空为 Runner 本机平台 |
| `build_args` | string | 空 | 追加的 build-args，每行 KEY=VALUE；内置已有 TAG、APP_VERSION、APP_COMMIT、GIT_COMMIT、REQUIRE_RELEASE_VERSION=1 |
| `push_latest` | boolean | `true` | 同时推送 :latest |
| `cache` | string | `registry` | 构建缓存：registry（存 GHCR 的 :buildcache，跨 tag 命中）、gha 或 none |
| `deploy_dir` | string | **必填** | 部署机上的部署目录 |
| `compose_file` | string | `docker-compose.yml` | 部署目录下的 compose 文件名 |
| `compose_content` | string | 空 | 非空时每次发版把它写入 compose_file，其中 `${IMAGE}` `${IMAGE_TAG}` 会替换为本次镜像；留空则沿用部署机已有文件（compose 中用 `${IMAGE}:${IMAGE_TAG}` 引用镜像） |
| `container_name` | string | 空 | 主容器名；填写后校验它运行的正是本次镜像，失败时给出回滚前镜像 |
| `registry_login` | boolean | `true` | 部署机用本次 GITHUB_TOKEN 登录 GHCR 再拉镜像（私有镜像需要） |
| `pre_deploy_command` | string | 空 | 部署机上 compose pull 之前执行的命令（工作目录为 deploy_dir，可用 $TAG $IMAGE） |
| `post_deploy_command` | string | 空 | 部署机上健康检查通过后执行的命令 |
| `health_check_command` | string | 空 | 部署机上的健康检查命令，失败会重试（如 `curl -sf http://localhost:8080/health`）；可用 $TAG |
| `health_check_retries` | number | `30` | 健康检查最多重试次数（每次间隔 2 秒） |
| `logs_on_failure` | number | `0` | 部署失败时打印的 compose 日志行数；0 不打印（日志可能含敏感业务数据） |
| `prune_images` | boolean | `true` | 部署成功后执行 docker image prune -f |
| `rollback_hint` | string | 空 | 部署失败时额外打印的回滚说明 |
| `site_url` | string | 空 | 公网站点根地址；用于线上验收和卡片「访问站点」按钮 |
| `version_path` | string | 空 | 公网版本接口路径，返回 JSON 且 .version 等于 Tag；留空跳过（站点有鉴权时请留空，改用 health_check_command） |
| `health_paths` | string | 空 | 公网健康检查路径，每行一个，要求 HTTP 200 |
| `verify_attempts` | number | `20` | 公网验收最多重试次数（每次间隔 3 秒） |
| `product_name` | string | 空 | 飞书卡片标题里的产品名；留空取仓库名 |
| `environment_label` | string | `生产环境` | 飞书卡片「环境」一栏（不要写主机名或 IP） |
| `feishu_notify` | string | 空 | 覆盖飞书通知开关（true/false）；留空读仓库变量 FEISHU_RELEASE_NOTIFY，再留空视为 true |

部署步骤的执行顺序：写入 `compose_content`（如有）→ `pre_deploy_command` → 登录 GHCR → `docker compose pull` → `docker compose up -d` → 校验 `container_name` 的镜像 → `health_check_command` 重试 → `post_deploy_command` → `docker image prune -f`。任一步失败都会打印容器状态、部署前运行的镜像和回滚建议。回滚就是用 `workflow_dispatch` 重新发布上一个 tag。

所有部署参数都在 Runner 上用 `printf %q` 转义后拼成脚本，base64 后传给部署机，命令里的引号、换行和 `$` 不会被二次解释。

### reusable-pages-ci.yml

| 参数 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `runs_on` | string | `ubuntu-latest` | Runner 标签；可填单个标签或 JSON 数组（如 `["self-hosted","linux"]`） |
| `node_version` | string | `24` | Node.js 版本（如 24、22.x）；留空则跳过 setup-node（自托管 Runner 未预装 Node 时前端构建工具需要） |
| `bun_version` | string | `latest` | Bun 版本（latest、1.x、1.2.3 等） |
| `bun_version_file` | string | 空 | 从文件读取 Bun 版本（如 package.json、.bun-version）；填写后忽略 bun_version |
| `working_directory` | string | `.` | 站点所在目录（monorepo 子目录时填写） |
| `install_command` | string | `bun install --frozen-lockfile` | 安装依赖命令 |
| `commands` | string | `bun run build` | 校验命令，每行一条、按顺序执行，任一失败即失败（如 bun run lint / bun test / bun run build） |
| `timeout_minutes` | number | `15` | Job 超时分钟数 |

## scripts/sync-repo-secrets.sh

把同一个 Secret 批量写入一组仓库。底层是 `gh secret set`，需要先执行 `gh auth login`，账号要有目标仓库的管理权限。脚本只打印来源和长度，**不会输出密钥值**。

```bash
# 从同名环境变量读取（推荐：先在当前 shell 里 export，或 read -s 后再执行）
scripts/sync-repo-secrets.sh FEISHU_RELEASE_WEBHOOK --repos "my-org/repo-a my-org/repo-b"

# 从另一个环境变量读取，目标仓库来自文件（每行一个 owner/repo，# 开头为注释）
scripts/sync-repo-secrets.sh CLOUDFLARE_API_TOKEN --from-env CF_TOKEN_PROD --repos-file repos.txt

# 从标准输入读取（例如密码管理器 CLI）
pass show ci/ssh-key | scripts/sync-repo-secrets.sh SSH_KEY --repos my-org/repo-a

# 先预演，确认要写入哪些仓库
scripts/sync-repo-secrets.sh SSH_HOST --repos-file repos.txt --dry-run
```

取值顺序：`--from-env` 指定的变量 → 与 Secret 同名的环境变量 → 管道 stdin → 交互式隐藏输入。任一仓库写入失败时，脚本以非零码退出，并列出失败的仓库。

## 维护约定

- 两个发版工作流里的「Release Gate」「线上验收 / 公网验收」「飞书发版通知」三段脚本内容一致，修改一处必须同步另一处。
- 第三方 Action 一律固定到完整 commit SHA（行尾注释标版本），升级时同步更新 SHA 与注释；`actions/*` 官方 Action 用大版本 tag。
- 提交前跑一遍校验：

  ```bash
  actionlint .github/workflows/*.yml
  shellcheck scripts/*.sh
  ```

- 不兼容的参数变更要发新的大版本 tag（`v2`），已接入的仓库按需升级。
