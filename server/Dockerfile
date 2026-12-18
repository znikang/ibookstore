FROM node:22-alpine

WORKDIR /app

# Ghostscript：上傳 PDF 時壓縮，讓 App 下載更快
RUN apk add --no-cache ghostscript
ENV NODE_ENV=production \
    DATA_DIR=/data \
    PORT=8080

COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

COPY server.js ./
COPY public ./public

# 以 root 執行：docker 自動建立的 ./data 資料夾是 root 擁有，非 root 使用者會寫不進去
RUN mkdir -p /data
VOLUME ["/data"]
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s CMD wget -qO- http://127.0.0.1:8080/healthz || exit 1

CMD ["node", "server.js"]
