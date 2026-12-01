# 星火内核 - 生产镜像
# 多阶段：deps 按锁文件装全部依赖 → builder 生产构建前端（npm run build:web＝vite build）
# → runner 只留生产依赖＋源码＋前端产物，并带上 FFmpeg 与 Python，以非 root 的 node 用户运行。
# 服务端 TypeScript 由 Node 直接执行（内置类型擦除，不需要编译），所以没有服务端构建阶段。
# 镜像在服务器侧构建（服务器是 ARM64，开发机构建的 x86_64 镜像不能拿来直接用）。
# 构建上下文＝仓库根，白名单见仓库根 .dockerignore。
# 只用经典构建器也支持的写法：服务器上的 Docker 不一定有 buildx。

# ---- deps：安装依赖（只有锁文件变动才重装）----
FROM node:22-bookworm-slim AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

# ---- builder：生产构建前端 ----
FROM node:22-bookworm-slim AS builder
WORKDIR /app
# Clerk 公钥在构建期写进前端产物。缺了它，前端会按访问域名反推出一个不存在的生产实例公钥，登录必然失败，
# 所以这里直接让构建失败，而不是打出一个登录不了的镜像。
ARG VITE_CLERK_PUBLISHABLE_KEY
RUN test -n "${VITE_CLERK_PUBLISHABLE_KEY}"
ENV VITE_CLERK_PUBLISHABLE_KEY=${VITE_CLERK_PUBLISHABLE_KEY}
COPY --from=deps /app/node_modules ./node_modules
COPY . .
RUN npm run build:web

# ---- runner：生产依赖＋源码＋产物＋外部运行时 ----
FROM node:22-bookworm-slim AS runner
# 监听 0.0.0.0:5000（与 Replit 上相同）；共享 nginx 的站点配置反代到这个端口
ENV NODE_ENV=production \
    HOST=0.0.0.0 \
    PORT=5000
WORKDIR /app
# FFmpeg：总装渲染、字幕烧录、视频质检。字幕默认字体是 Microsoft YaHei（Windows 字体），
# 容器里用 Noto Sans CJK 顶替；DejaVu 是质检缩略图上时间标签用的字体。
# 最后一条 fc-match 是自检：字体映射没生效就让构建失败。
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
      ffmpeg fonts-dejavu-core fonts-noto-cjk fontconfig python3 python3-venv \
    && rm -rf /var/lib/apt/lists/* \
    && printf '%s\n' \
      '<?xml version="1.0"?>' \
      '<!DOCTYPE fontconfig SYSTEM "fonts.dtd">' \
      '<fontconfig>' \
      '  <alias binding="same">' \
      '    <family>Microsoft YaHei</family>' \
      '    <prefer><family>Noto Sans CJK SC</family></prefer>' \
      '  </alias>' \
      '</fontconfig>' > /etc/fonts/conf.d/60-starforge-yahei.conf \
    && fc-cache -f \
    && fc-match -f '%{family}\n' 'Microsoft YaHei' | grep -q '^Noto Sans CJK SC'
# Python：参考图预处理、人脸井字、隐私遮罩。系统 Python 不让直接装包，装进虚拟环境并放到 PATH 最前，
# 代码里默认的 python3 就指向它。
# 两份依赖清单只写了版本下限（没有锁文件），这里用约束把版本钉死成本地验证过的这一套，
# 服务器（ARM64）构建出来的镜像才和本地验证过的是同一套依赖。
COPY requirements-face-grid.txt requirements-reference-upload.txt ./
RUN python3 -m venv /opt/venv \
    && printf '%s\n' 'opencv-python-headless==5.1.0.95' 'numpy==2.4.6' 'Pillow==13.0.0' > /tmp/python-constraints.txt \
    && /opt/venv/bin/pip install --no-cache-dir -c /tmp/python-constraints.txt \
      -r requirements-face-grid.txt -r requirements-reference-upload.txt \
    && /opt/venv/bin/python -c "import cv2, numpy, PIL; print('cv2', cv2.__version__, 'numpy', numpy.__version__, 'Pillow', PIL.__version__)"
ENV PATH="/opt/venv/bin:${PATH}"

COPY package.json package-lock.json ./
COPY --from=deps /app/node_modules ./node_modules
RUN npm prune --omit=dev --no-audit --no-fund
COPY --from=builder --chown=node:node /app/src ./src
COPY --from=builder --chown=node:node /app/scripts ./scripts
COPY --from=builder --chown=node:node /app/dist ./dist
# 数据目录沿用 Replit 上的绝对路径：数据库里保存的媒体路径都是这个前缀，路径不变就不用改写数据库。
# 这两个目录要挂命名卷；先把属主设成 node，新卷初始化时会继承这个属主。
# Codex 默认的 bubblewrap 沙箱要创建用户命名空间，默认安全设置的容器里起不来；改用它自带的 Landlock 沙箱
# （同样只读、禁网，已实测），容器因此不需要任何额外权限。登录卷首次创建时会带上这份配置。
RUN mkdir -p /home/runner/starforge-data /home/node/.codex \
    && chown node:node /home/runner/starforge-data /home/node/.codex \
    && printf '%s\n' '[features]' 'use_legacy_landlock = true' > /home/node/.codex/config.toml \
    && chown node:node /home/node/.codex/config.toml
USER node
EXPOSE 5000
CMD ["node", "scripts/start-production.mjs"]
