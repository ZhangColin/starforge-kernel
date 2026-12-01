#!/usr/bin/env bash
# 外部冒烟断言（单一事实源）。消费方三处——运维入口 deploy/server.sh smoke、本地试运行 deploy/local.sh smoke、
# 一键发布 deploy/release.sh 的最后一步——同一组断言，改断言只改这里。
# 判定面＝共享 nginx 的公网入口行为：Host/SNI 都用真实域名、--resolve 指到 127.0.0.1（真实 TLS 握手）。
# 实际状态码如实输出；任一断言不过即非零退出。
# 域名由调用方经 DOMAIN 传入（取自 deploy/nginx/starforge-kernel.conf，脚本内不重复写域名）；
# ENV_FILE 是环境值文件，脚本从里面读前端产物本应带上的 Clerk 公钥。
# 本地试运行的端口不是 443/80 时传 HTTPS_PORT / HTTP_PORT；证书是自签时传 SELF_SIGNED_CERT=1（跳过证书链校验）。
set -uo pipefail

[ -n "${DOMAIN:-}" ] && [ -f "${ENV_FILE:-}" ] || {
  echo "用法：DOMAIN=<域名> ENV_FILE=<环境值文件> [HTTPS_PORT=443 HTTP_PORT=80 SELF_SIGNED_CERT=0] bash deploy/smoke-remote.sh（退出码 64）" >&2
  exit 64
}
PUBLISHABLE_KEY=$(grep -E '^VITE_CLERK_PUBLISHABLE_KEY=' "$ENV_FILE" | tail -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' || true)
[ -n "$PUBLISHABLE_KEY" ] || { echo "错误：$ENV_FILE 里没有 VITE_CLERK_PUBLISHABLE_KEY（退出码 64）" >&2; exit 64; }
HTTPS_PORT="${HTTPS_PORT:-443}"
HTTP_PORT="${HTTP_PORT:-80}"
INSECURE=""
[ "${SELF_SIGNED_CERT:-0}" = "1" ] && INSECURE="-k"
fail=0

# 下面四个函数的 $1 都是路径。默认不带 -k：用系统信任库校验证书链与域名
https_code() { curl -s $INSECURE -m 20 -o /dev/null -w '%{http_code}' --resolve "$DOMAIN:$HTTPS_PORT:127.0.0.1" "https://$DOMAIN:$HTTPS_PORT$1"; }
https_body() { curl -s $INSECURE -m 30 --resolve "$DOMAIN:$HTTPS_PORT:127.0.0.1" "https://$DOMAIN:$HTTPS_PORT$1"; }
http_code() { curl -s -m 20 -o /dev/null -w '%{http_code}' --resolve "$DOMAIN:$HTTP_PORT:127.0.0.1" "http://$DOMAIN:$HTTP_PORT$1"; }
http_redirect() { curl -s -m 20 -o /dev/null -w '%{redirect_url}' --resolve "$DOMAIN:$HTTP_PORT:127.0.0.1" "http://$DOMAIN:$HTTP_PORT$1"; }

# 1. HTTP → HTTPS：由共享 nginx 直接 301，请求不到应用
redirect_code=$(http_code "/?check=1")
redirect_loc=$(http_redirect "/?check=1")
if [ "$redirect_code" = "301" ] && [[ "$redirect_loc" == https://$DOMAIN/* ]]; then
  echo "   ✓ HTTP→HTTPS 跳转：$redirect_code → $redirect_loc"
else
  echo "   ✗ HTTP→HTTPS 跳转断言失败：实际 $redirect_code，Location=$redirect_loc（期望 301 → https://$DOMAIN/...）"
  fail=1
fi

# 2. 证书链可信＋应用在线：首页是前端页面壳，不需要登录
#    000＝证书不被信任/握手失败；502＝应用容器没起来；500＝镜像里缺前端产物
home_code=$(https_code "/")
if [ "$home_code" = "200" ]; then
  if [ -n "$INSECURE" ]; then
    echo "   ○ HTTPS 首页：200（自签证书，未校验证书链）"
  else
    echo "   ✓ 证书链与域名校验通过（系统信任库），HTTPS 首页：200"
  fi
else
  echo "   ✗ 证书校验或首页断言失败：实际 $home_code（期望 200；000＝证书不被信任/握手失败，查 deploy/certs/ 是否为完整证书链；502＝应用没起来，查 deploy/server.sh logs）"
  fail=1
fi

# 3. 鉴权生效：未登录访问接口必须 401（任何其他值都判失败，不把 502/错误页当成功）
health_code=$(https_code "/api/health")
health_body=$(https_body "/api/health")
if [ "$health_code" = "401" ] && [[ "$health_body" == *UNAUTHORIZED* ]]; then
  echo "   ✓ 未登录接口 /api/health：401 UNAUTHORIZED（应用与鉴权中间件都在工作）"
else
  echo "   ✗ 鉴权断言失败：实际 $health_code $health_body（期望 401，正文含 UNAUTHORIZED）"
  fail=1
fi

# 4. 公开图床路由：/ref/* 不需要登录（供应商的下载器不带凭据），不存在的文件由应用回 404
ref_code=$(https_code "/ref/smoke-not-exist-000000.png")
if [ "$ref_code" = "404" ]; then
  echo "   ✓ 公开图床路由 /ref/*：404（请求到达应用，未登录不被拦）"
else
  echo "   ✗ 公开图床路由断言失败：实际 $ref_code（期望 404）"
  fail=1
fi

# 5. 前端产物带着正确的 Clerk 公钥：构建时漏传构建参数，前端会拿一个不存在的公钥，页面能打开但登录必失败
#    （响应先取回变量再匹配：grep -q 命中即退出，接在管道里会让 curl 因 SIGPIPE 报错）
bundle=$(grep -oE '/assets/index-[A-Za-z0-9_-]+\.js' <<< "$(https_body "/")" | head -1)
bundle_js=""
[ -n "$bundle" ] && bundle_js=$(https_body "$bundle")
if [ -n "$bundle" ] && grep -qF -- "$PUBLISHABLE_KEY" <<< "$bundle_js"; then
  echo "   ✓ 前端产物已写入 Clerk 公钥（与环境值一致）"
else
  echo "   ✗ 前端产物断言失败：${bundle:-首页里找不到前端脚本} 里没有环境值文件中的 Clerk 公钥（登录会失败）"
  fail=1
fi

[ "$fail" = 0 ] || exit 1
