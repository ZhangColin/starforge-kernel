#!/usr/bin/env bash
# 部署物静态契约检查——只读仓库文件，不构建镜像、不起容器、不连服务器。
# 每条验收标准对应一组断言；任一 FAIL 退出码为 1。改任何部署物后跑它回归（PowerShell 里：bash deploy/validate.sh）。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail=0
ok() { printf 'PASS  %s\n' "$1"; }
bad() { printf 'FAIL  %s\n' "$1"; fail=1; }
check() {
  local name="$1" file="$2" pattern="$3" invert="${4:-}"
  if [ ! -f "$file" ]; then
    bad "$name（缺文件 $file）"
    return
  fi
  if grep -Eq -- "$pattern" "$file" 2>/dev/null; then
    [ -n "$invert" ] && bad "$name" || ok "$name"
  else
    [ -n "$invert" ] && ok "$name" || bad "$name"
  fi
}
check_sh() {
  local name="$1" file="$2"
  if [ ! -f "$file" ]; then
    bad "$name（缺文件 $file）"
    return
  fi
  if bash -n "$file" 2>/dev/null; then
    ok "$name"
  else
    bad "$name（bash -n 语法错误）"
  fi
}
# Git Bash 的 grep 读文件时看不到 \r，换行符用 file 判
check_lf() {
  local name="$1" file="$2"
  if [ ! -f "$file" ]; then
    bad "$name（缺文件 $file）"
  elif file "$file" | grep -q 'CRLF'; then
    bad "$name（$file 含 CRLF）"
  else
    ok "$name"
  fi
}

APP='deploy/app.compose.yml'
DOCKERFILE='deploy/app.Dockerfile'
CONF='deploy/nginx/starforge-kernel.conf'
ENVX='deploy/env.app.example'
BUNDLE_SH='deploy/build-bundle.sh'
REL='deploy/release.sh'
OPS='deploy/server.sh'
SMOKE='deploy/smoke-remote.sh'
IMPORT='deploy/import-data.sh'
IMPORT_IN='deploy/import-data-in-container.sh'
LOCAL='deploy/local.sh'
# 与 deploy/release.sh 的占位值判定同一个式子：赋值行的值是 CHANGE_ME
PLACEHOLDER_VALUE='^[A-Za-z_][A-Za-z0-9_]*="?CHANGE_ME"?'

echo '== A. 镜像与生产编排 =='
check 'Dockerfile deps 阶段（按锁文件装依赖）' "$DOCKERFILE" '^FROM node:22-bookworm-slim AS deps$'
check 'Dockerfile builder 阶段（前端构建）' "$DOCKERFILE" '^FROM node:22-bookworm-slim AS builder$'
check 'Dockerfile runtime 阶段只留生产依赖与产物' "$DOCKERFILE" '^FROM node:22-bookworm-slim AS runner$'
check 'Dockerfile 固化 NODE_ENV=production' "$DOCKERFILE" 'ENV NODE_ENV=production'
check 'Dockerfile 以非 root 用户运行' "$DOCKERFILE" '^USER node$'
check 'Dockerfile 声明 Clerk 公钥构建参数' "$DOCKERFILE" '^ARG VITE_CLERK_PUBLISHABLE_KEY$'
check 'Dockerfile 缺 Clerk 公钥时构建失败（不打出登录不了的镜像）' "$DOCKERFILE" '^RUN test -n "\$\{VITE_CLERK_PUBLISHABLE_KEY\}"$'
check 'Dockerfile 带上 FFmpeg 与中文字体' "$DOCKERFILE" 'ffmpeg fonts-dejavu-core fonts-noto-cjk'
check 'Dockerfile 字体映射自检（Microsoft YaHei → Noto Sans CJK SC）' "$DOCKERFILE" "fc-match .*'Microsoft YaHei' \| grep -q '\^Noto Sans CJK SC'"
check 'Dockerfile 装 Python 依赖清单' "$DOCKERFILE" '-r requirements-face-grid.txt -r requirements-reference-upload.txt'
check 'Dockerfile 数据目录沿用 Replit 上的路径且归 node' "$DOCKERFILE" 'chown node:node /home/runner/starforge-data'
check 'Dockerfile Codex 沙箱改用 Landlock（默认安全设置的容器里 bubblewrap 起不来）' "$DOCKERFILE" 'use_legacy_landlock = true'
check 'Dockerfile 启动命令与 Replit 上相同' "$DOCKERFILE" '^CMD \["node", "scripts/start-production\.mjs"\]$'
check 'compose 显式项目名（防同目录多 compose 撞默认项目名）' "$APP" '^name: starforge-kernel$'
check 'compose 显式镜像名（防构建产物同名互相覆盖）' "$APP" '^[[:space:]]+image: starforge-kernel:'
check 'compose 容器名 starforge-kernel（即 nginx 配置里的上游名）' "$APP" '^[[:space:]]+container_name: starforge-kernel$'
check 'compose 把 Clerk 公钥传给前端构建' "$APP" '^[[:space:]]+VITE_CLERK_PUBLISHABLE_KEY: \$\{VITE_CLERK_PUBLISHABLE_KEY:\?'
check 'compose 仅接入 external webnet' "$APP" '^[[:space:]]+external: true$'
check 'compose 不映射宿主端口（对外只经共享 nginx）' "$APP" '^[[:space:]]+ports:' invert=1
check 'compose 经 env_file 注入环境值（../.env.production，相对 compose 文件解析）' "$APP" '^[[:space:]]+- \.\./\.env\.production$'
check 'compose 配有健康检查' "$APP" '^[[:space:]]+healthcheck:'
check 'compose 重启策略 unless-stopped' "$APP" '^[[:space:]]+restart: unless-stopped$'
data_dir=$(grep -E '^[[:space:]]+KERNEL_DATA_DIR: ' "$APP" | awk '{print $2}')
if [ -n "$data_dir" ] && grep -Eq -- "^      - data:${data_dir}\$" "$APP"; then
  ok "compose 数据卷挂载点与 KERNEL_DATA_DIR 一致（$data_dir）"
else
  bad 'compose 数据卷挂载点必须等于 KERNEL_DATA_DIR（数据库里的媒体路径靠它）'
fi
check 'compose 数据卷用固定名（down 不删数据）' "$APP" '^[[:space:]]+name: starforge-kernel_data$'

echo '== B. 构建上下文与打包清单一致 =='
check '.dockerignore 是白名单（先整体忽略）' .dockerignore '^\*$'
check '.dockerignore 不放行 node_modules（本机是 Windows 二进制，不能进 Linux 镜像）' .dockerignore '^!node_modules' invert=1
check '.dockerignore 不放行 .env / temp.env（密钥不进镜像）' .dockerignore '^!\.env|^!temp\.env' invert=1
# 打包白名单里的构建输入，.dockerignore 必须逐项放行——服务器构建与本地试运行才用同一份内容；
# 反过来 .dockerignore 放行的路径也必须在打包清单里，否则服务器上会缺文件
include_block=$(sed -n '/^INCLUDE=(/,/^)/p' "$BUNDLE_SH")
n_total=0; n_ok=0
for p in $(printf '%s\n' "$include_block" | grep -oE '^  [a-zA-Z0-9._-]+$' | tr -d ' ' | grep -vx deploy); do
  n_total=$((n_total + 1))
  if grep -qx -- "!$p" .dockerignore; then n_ok=$((n_ok + 1)); else bad ".dockerignore 未放行打包清单里的构建输入 $p"; fi
done
if [ "$n_total" -eq 0 ]; then bad '读不出 build-bundle.sh 的 INCLUDE 清单'; fi
if [ "$n_ok" -gt 0 ] && [ "$n_ok" -eq "$n_total" ]; then ok "打包清单里的 $n_total 项构建输入 .dockerignore 全部放行"; fi
for p in $(grep -oE '^![a-zA-Z0-9._-]+' .dockerignore | tr -d '!'); do
  if printf '%s\n' "$include_block" | grep -qx -- "  $p"; then ok ".dockerignore 放行的 $p 在打包清单里"; else bad ".dockerignore 放行的 $p 不在打包清单里（服务器上会缺这个文件）"; fi
done

echo '== C. 共享 nginx 接入配置 =='
check '站点配置存在' "$CONF" '.'
check '不声明 default_server（归 infra 兜底）' "$CONF" 'listen.*default_server' invert=1
check '80 统一跳转 HTTPS（301，保留 URI 与查询串）' "$CONF" 'return 301 https://\$host\$request_uri;'
check '443 TLS 终止' "$CONF" 'listen 443 ssl;'
check '证书引用自己名下的门禁安装路径 certs/starforge-kernel/' "$CONF" '^[[:space:]]*ssl_certificate[[:space:]]+/etc/nginx/certs/starforge-kernel/[^;[:space:]]+;'
check '私钥引用自己名下的门禁安装路径 certs/starforge-kernel/' "$CONF" '^[[:space:]]*ssl_certificate_key[[:space:]]+/etc/nginx/certs/starforge-kernel/[^;[:space:]]+\.key;'
other_certs=$(grep -oE '/etc/nginx/certs/[^/]+' "$CONF" | grep -vx '/etc/nginx/certs/starforge-kernel' || true)
if [ -z "$other_certs" ]; then ok '证书路径只引用自己名下的 certs/starforge-kernel/（不碰别的服务）'; else bad "证书路径引用了别的服务的目录：$other_certs"; fi
check '代理传递 Host' "$CONF" 'proxy_set_header Host \$host;'
check '代理传递客户端 IP' "$CONF" 'proxy_set_header X-Real-IP \$remote_addr;'
check '代理传递转发链' "$CONF" 'proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;'
check '代理传递协议头' "$CONF" 'proxy_set_header X-Forwarded-Proto \$scheme;'
check 'resolver 收在 server 块内（http 层已有 aiplatform.conf 的 resolver，同层重复会启动失败）' "$CONF" '^[[:space:]]+resolver 127\.0\.0\.11 '
check '上游用变量形式 proxy_pass（容器重建后重新解析）' "$CONF" 'proxy_pass http://\$upstream_app:5000;'
check '上游名等于应用容器名' "$CONF" 'set \$upstream_app starforge-kernel;'
check '请求体上限 300m（应用侧回传视频单文件 250MB）' "$CONF" 'client_max_body_size 300m;'
check '大响应不落盘缓冲（视频 Range 读取）' "$CONF" 'proxy_buffering off;'
check '长请求读超时（同步型 AI 任务，对齐应用侧 30 分钟）' "$CONF" 'proxy_read_timeout 1800s;'
check_lf '站点配置恒 LF' "$CONF"
# server_name：恰好两处、单行、同一个名字（门禁按单行抽取做撞车检测；脚本从第一行读域名）
names=$(grep -E '^[[:space:]]*server_name[[:space:]]' "$CONF" | sed -E 's/^[[:space:]]*server_name[[:space:]]+//; s/;.*$//' || true)
if [ "$(printf '%s\n' "$names" | sort -u | wc -l)" = 1 ] && [ "$(printf '%s\n' "$names" | grep -c .)" = 2 ]; then
  ok "server_name 两处一致、单行书写：$(printf '%s\n' "$names" | head -1)"
else
  bad "server_name 须恰好两行且相同（实际：$(printf '%s\n' "$names" | tr '\n' ' ')）"
fi

echo '== D. Replit 依赖已解除 =='
check '锁文件不再含 Replit 内网包代理地址' package-lock.json 'replit' invert=1
resolved_total=$(grep -c '"resolved": ' package-lock.json)
resolved_public=$(grep -c '"resolved": "https://registry\.npmjs\.org/' package-lock.json)
if [ "$resolved_total" -gt 0 ] && [ "$resolved_total" = "$resolved_public" ]; then
  ok "锁文件 $resolved_total 条下载地址全部指向公共仓库"
else
  bad "锁文件有 $(( resolved_total - resolved_public )) 条下载地址不是公共仓库（离开 Replit 装不了）"
fi
check 'package.json 不依赖 Replit SDK' package.json '@replit/' invert=1
if grep -rqE 'REPLIT_|replit\.(com|dev|app|internal|local)' src web/src scripts --include='*.ts' --include='*.tsx' --include='*.mjs' --include='*.py' 2>/dev/null; then
  bad '源码或脚本里有 Replit 专属环境变量／地址'
else
  ok '源码与脚本不引用 Replit 专属环境变量／地址'
fi
check '前端从 VITE_CLERK_PUBLISHABLE_KEY 读 Clerk 公钥' web/src/main.tsx 'import\.meta\.env\.VITE_CLERK_PUBLISHABLE_KEY'
check '服务器环境变量模板含前端公钥' "$ENVX" '^VITE_CLERK_PUBLISHABLE_KEY='
check '服务器环境变量模板含后端公钥' "$ENVX" '^CLERK_PUBLISHABLE_KEY='
check '服务器环境变量模板含后端 Secret key' "$ENVX" '^CLERK_SECRET_KEY='
check '服务器环境变量模板默认关闭发行自动化（依赖 Windows 浏览器）' "$ENVX" '^KERNEL_DISTRIBUTION_AUTOMATION_ENABLED=0$'

echo '== E. 服务器环境变量模板 =='
check '模板只放占位值（发布脚本拒绝仍含 CHANGE_ME 的文件）' "$ENVX" '^CLERK_SECRET_KEY=CHANGE_ME$'
check '模板不含任何真实密钥' "$ENVX" '=(sk|pk)_(test|live)_[A-Za-z0-9._+/=-]{16,}' invert=1

echo '== F. 全部脚本语法 =='
for f in deploy/*.sh; do check_sh "$f 语法（bash -n）" "$f"; done
if command -v node >/dev/null 2>&1; then
  if node --check deploy/inspect-data.mjs 2>/dev/null; then ok 'deploy/inspect-data.mjs 语法（node --check）'; else bad 'deploy/inspect-data.mjs 语法（node --check）'; fi
fi

echo '== G. 一键发布链路 =='
check '打包拒绝脏工作区' "$BUNDLE_SH" '工作区有未提交改动'
check '带脏打包逃生开关 ALLOW_DIRTY＋醒目警告' "$BUNDLE_SH" 'ALLOW_DIRTY'
check '部署包记录 HEAD revision（REVISION 文件）' "$BUNDLE_SH" 'rev-parse HEAD > .*REVISION'
check '打包走 git archive（已提交源码，恒 LF）' "$BUNDLE_SH" 'git .*archive HEAD'
check '打包按白名单导出' "$BUNDLE_SH" 'INCLUDE=\('
check '打包排除断言：证书/私钥' "$BUNDLE_SH" "-name '\\*\\.pem' -o -name '\\*\\.key'"
check '打包排除断言：temp.env（Replit 环境配置，带密钥）' "$BUNDLE_SH" "-name 'temp\\.env'"
check '打包排除断言：数据库' "$BUNDLE_SH" "-name '\\*\\.sqlite'"
check '打包排除断言：数据包' "$BUNDLE_SH" "-name '\\*\\.tar\\.gz'"
check '打包排除断言：.env*' "$BUNDLE_SH" "-o -name '\\.env\\*'"
check 'bundle 命名 starforge-kernel-deploy-*' "$BUNDLE_SH" 'starforge-kernel-deploy-'
check '默认目标 ubuntu@3.70.172.160（沿用 aiplatform / SiounexPP）' "$REL" 'SERVER_HOST="\$\{SERVER_HOST:-3\.70\.172\.160\}"'
check '默认密钥沿用 aiplatform（semgravio-eu-1.pem）' "$REL" 'semgravio-eu-1\.pem'
check '远端应用目录 starforge-kernel（可覆盖）' "$REL" 'REMOTE_DIR="\$\{REMOTE_DIR:-starforge-kernel\}"'
check 'infra 目录 semgravio-infra（可覆盖）' "$REL" 'INFRA_DIR="\$\{INFRA_DIR:-semgravio-infra\}"'
check '域名与证书文件名取自站点配置（换域名不用改脚本）' "$REL" 'server_name.*"\$CONF"|"\$CONF".*server_name'
check '本机环境值仍有占位值时拒绝上传（防覆盖服务器上可用的值）' "$REL" 'CHANGE_ME.*\.env\.production'
check '远端前置检查含占位值判定' "$REL" 'CHANGE_ME.*"\$ENV_FILE"'
# 占位值检查只认赋值行的值：模板注释里也提到 CHANGE_ME，整文件匹配会让照模板填好值的环境值永远发不出去
tmp_env=$(mktemp)
sed -E 's/^([A-Za-z_][A-Za-z0-9_]*)=CHANGE_ME$/\1=filled-in/' "$ENVX" > "$tmp_env"
if grep -qE "$PLACEHOLDER_VALUE" "$ENVX" && ! grep -qE "$PLACEHOLDER_VALUE" "$tmp_env"; then
  ok '占位值检查只看赋值行：按模板填好值的环境值文件不会因注释被误拒'
else
  bad '占位值检查有问题：模板本身应命中占位值，填好值后不应再命中'
fi
rm -f "$tmp_env"
check '前置检查含共享 nginx 健康' "$REL" 'semgravio-nginx'
check '前置检查含 webnet' "$REL" 'docker network inspect webnet'
check '前置检查含 Clerk 公钥格式' "$REL" 'CLERK_PUBLISHABLE_KEY 格式'
check '前置检查含 Clerk Secret key 格式（截断或填错的密钥在这一步就被拦下）' "$REL" 'CLERK_SECRET_KEY 格式'
check '前置检查含前端公钥与后端公钥一致' "$REL" 'VITE_CLERK_PUBLISHABLE_KEY 必须与'
check '前置检查含证书文件在场（文件名取自站点配置）' "$REL" 'CERT_NAMES'
check '前置检查含门禁脚本在场' "$REL" 'install-nginx-conf\.sh'
check '解包不覆盖现网 env 与证书（git archive 产物＋解包后现网输入复核）' "$REL" '解包后 .* 丢失'
check '服务器构建带 --env-file（前端公钥取自环境值文件）' "$REL" 'docker compose --env-file \.env\.production -f deploy/app\.compose\.yml up -d --build'
check 'conf 与证书只经门禁安装' "$REL" 'install-nginx-conf\.sh" "\$SERVICE"'
check '发布含上传步骤（scp）' "$REL" 'scp -q -i'
check 'SKIP_BUILD=1 复用现有包开关' "$REL" 'SKIP_BUILD'
check '发布冒烟走共用脚本 deploy/smoke-remote.sh' "$REL" 'bash deploy/smoke-remote\.sh'
# 门禁 reload 的瞬间旧 nginx 进程还在应答；就绪探测若带 -k，别的站点会替本站回 200，冒烟就会打到旧配置
check '就绪探测不带 -k（必须由本站证书应答，别的站点冒充不了）' "$REL" "until \[ \"\\\$\(curl -s -o /dev/null -w '%\{http_code\}' --resolve"
check '运维冒烟与发布冒烟共用同一脚本（运维入口侧）' "$OPS" 'smoke-remote\.sh'
check '运维冒烟的域名同样取自站点配置' "$OPS" 'server_name.*"\$CONF"'
check '冒烟走真实 SNI（--resolve，不依赖隐式 443 兜底）' "$SMOKE" 'resolve'
check '冒烟断言 HTTP→HTTPS 301' "$SMOKE" '"301"'
check '冒烟默认用系统信任库校验证书链（只有声明自签证书才加 -k）' "$SMOKE" '^\[ "\$\{SELF_SIGNED_CERT:-0\}" = "1" \] && INSECURE="-k"$'
check '冒烟断言未登录接口 401（鉴权生效）' "$SMOKE" '"401"'
check '冒烟断言公开图床路由 /ref/*' "$SMOKE" '/ref/'
check '冒烟断言前端产物带 Clerk 公钥' "$SMOKE" 'grep -qF -- "\$PUBLISHABLE_KEY"'
check '冒烟的域名与公钥由调用方传入（脚本内不重复写）' "$SMOKE" 'starforge\.semgravio\.com|pk_test_|pk_live_' invert=1
check '数据导入上传后校验 sha256' "$IMPORT" 'sha256sum'
# 变量名后面直接跟下划线加字母时，bash 会把整个串当成另一个变量名（$SERVICE_data ≠ ${SERVICE}_data）；
# 这类错误只在服务器上执行到那一行才暴露
for f in deploy/*.sh; do
  [ "$f" = deploy/validate.sh ] && continue    # 本文件自己的注释里就有这个反例
  check "$f 没有把变量名与后缀直接拼在一起" "$f" '\$[A-Z]+_(data|codex|db|name|path|file)[[:space:]":]' invert=1
done
check '数据导入失败时现有数据保留并重启应用' "$IMPORT" '现有数据原样保留'
check '数据导入删除服务器上的数据包副本' "$IMPORT" 'rm -f "\$HOME/\$PKG_NAME"'
check '数据导入经辅助容器执行' "$IMPORT" '/deploy/import-data-in-container\.sh'
check '数据导入先解到临时目录、校验通过才替换' "$IMPORT_IN" 'inspect-data\.mjs'
check '数据导入校验失败时带走临时目录' "$IMPORT_IN" "trap 'rm -rf \"\\\$INCOMING\"' EXIT"
check '旧数据挪进 .prev-* 而不是直接删' "$IMPORT_IN" '\.prev-\$\(date'

echo '== H. 秘密值不入仓、不进镜像 =='
check '.gitignore 忽略 .env' .gitignore '^\.env$'
check '.gitignore 忽略 .env.*（含 .env.production）' .gitignore '^\.env\.\*$'
check '.gitignore 放行模板 .env.example' .gitignore '^!\.env\.example$'
check '.gitignore 忽略证书目录 deploy/certs/' .gitignore '^deploy/certs/$'
check '.gitignore 忽略本地试运行的自签证书 deploy/local/certs/' .gitignore '^deploy/local/certs/$'
check '.gitignore 忽略 SQLite 数据库' .gitignore '^\*\.sqlite$'
if command -v git >/dev/null 2>&1; then
  tracked=$(git ls-files -- deploy/certs deploy/local/certs .env .env.production '*.sqlite' 2>/dev/null || true)
  if [ -z "$tracked" ]; then ok '证书、私钥、环境值文件、数据库均未被 git 跟踪'; else bad "以下文件被 git 跟踪：$(printf '%s\n' "$tracked" | tr '\n' ' ')"; fi
  if [ -z "$(git ls-files -- temp.env)" ]; then
    ok 'temp.env（Replit 环境配置，带密钥）未被 git 跟踪'
  else
    bad 'temp.env 带 Clerk 密钥却被 git 跟踪（git rm --cached temp.env 并加入 .gitignore；已推送过的密钥要作废重发）'
  fi
fi

echo '== I. 本地运行 =='
check '本地编排存在' deploy/app-local.compose.yml '^name: starforge-kernel-local$'
check '本地应用容器与生产同名（站点配置可原样使用）' deploy/app-local.compose.yml '^[[:space:]]+container_name: starforge-kernel$'
check '本地应用用同一个 Dockerfile 构建' deploy/app-local.compose.yml 'dockerfile: deploy/app\.Dockerfile'
check '本地 nginx 用与共享 nginx 相同的镜像' deploy/app-local.compose.yml 'image: nginx:1\.30\.6-alpine'
check '本地 nginx 挂载的就是生产站点配置' deploy/app-local.compose.yml '\.\./deploy/nginx/starforge-kernel\.conf:/etc/nginx/conf\.d/starforge-kernel\.conf:ro'
check '本地 nginx 只绑回环地址' deploy/app-local.compose.yml '"127\.0\.0\.1:\$\{LOCAL_HTTPS_PORT:-8453\}:443"'
check '本地 nginx 主体存在' deploy/local/nginx.conf 'include /etc/nginx/conf\.d/\*\.conf;'
check 'local.sh 的 up / import-data / smoke 子命令' "$LOCAL" 'import-data\)|smoke\)|up\)'
check 'local.sh 的证书文件名取自站点配置' "$LOCAL" 'conf_cert_name'
check '本地冒烟声明自签证书（只跳过证书链校验）' "$LOCAL" 'SELF_SIGNED_CERT=1'

echo '== J. 换行符（部署物恒 LF） =='
for f in deploy/*.sh deploy/*.yml deploy/*.Dockerfile deploy/*.example deploy/nginx/*.conf deploy/local/nginx.conf .dockerignore; do
  check_lf "$f 恒 LF" "$f"
done

echo '== K. 运维入口 =='
for c in 'status\)' 'logs\)' 'restart\)' 'smoke\)' 'dump\)' 'dump-all\)' 'restore-db|restore-all\)' 'codex-login\)' 'sh\)'; do
  check "运维入口子命令 $c" "$OPS" "^  $c"
done
check '未知子命令用法＋非零退出' "$OPS" 'exit 64'
check '数据库备份用应用自带的一致性快照脚本' "$OPS" 'scripts/backup-database\.mjs'
check '数据库备份直接取快照子目录，备份目录下就是 kernel.sqlite（不多一层时间戳目录）' "$OPS" '^docker cp "\$SERVICE:\$root/\$\(docker exec .*"\$HOME/\$name"$'
check '数据库备份在容器里的中转目录每次唯一（上次中断的残留不会让这次取到两个子目录）' "$OPS" '^root="/tmp/kernel-backup-\$\(date \+%Y%m%d-%H%M%S\)"$'
check '完整备份无论成败都把应用拉起来' "$OPS" "trap 'docker start"
check '完整备份不含历次导入、恢复留在卷内的旧数据目录' "$OPS" "--exclude='\./\.restore-\*'"
RESTORE='deploy/restore-in-container.sh'
check '恢复经辅助容器执行 deploy/restore-in-container.sh' "$OPS" '/deploy/restore-in-container\.sh'
check '恢复失败时现有数据保留并重启应用' "$OPS" '现有数据原样保留'
check '恢复脚本：先取到临时目录并校验数据库，通过了才替换' "$RESTORE" 'inspect-data\.mjs "\$WORK/new/kernel\.sqlite" "\$DATA"'
check '恢复脚本：校验不过时带走临时目录' "$RESTORE" "trap 'rm -rf \"\\\$WORK\"' EXIT"
check '恢复脚本：换上之后取消清除，旧数据留在 old/ 供人工确认' "$RESTORE" '^trap - EXIT$'
check '恢复脚本：只恢复数据库时媒体文件不动' "$RESTORE" 'for entry in "\$DATA"/kernel\.sqlite\*; do mv'

echo
if [ "$fail" -eq 0 ]; then
  echo '全部静态契约检查通过（未构建、未起容器、未连服务器）。'
else
  echo '存在未通过的静态契约检查。'
fi
exit "$fail"
