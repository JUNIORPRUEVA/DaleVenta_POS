#!/bin/sh
set -eu

WEB_ROOT="/usr/share/nginx/html"
ENV_FILE="$WEB_ROOT/assets/.env"
EXAMPLE_FILE="$WEB_ROOT/assets/.env.example"
NGINX_CONF="/etc/nginx/conf.d/default.conf"

js_escape() {
  # Escape backslashes and double quotes for safe JS string literals.
  printf '%s' "$1" | sed 's/\\\\/\\\\\\\\/g; s/"/\\"/g'
}

# Ensure the env file exists (so flutter_dotenv can load it as an asset).
if [ ! -f "$ENV_FILE" ] && [ -f "$EXAMPLE_FILE" ]; then
  cp "$EXAMPLE_FILE" "$ENV_FILE"
fi

# If EasyPanel provides runtime env vars, write them into the asset env file.
# This avoids rebuilding the image just to change API endpoints.
if [ "${API_BASE_URL:-}" != "" ] || [ "${API_TIMEOUT_MS:-}" != "" ] || [ "${META_PIXEL_ID:-}" != "" ] || [ "${MARKETING_ANALYTICS_DEBUG:-}" != "" ]; then
  {
    echo "# Generated at container start"
    if [ "${API_BASE_URL:-}" != "" ]; then
      echo "API_BASE_URL=${API_BASE_URL}"
    fi
    if [ "${API_TIMEOUT_MS:-}" != "" ]; then
      echo "API_TIMEOUT_MS=${API_TIMEOUT_MS}"
    fi
    if [ "${META_PIXEL_ID:-}" != "" ]; then
      echo "META_PIXEL_ID=${META_PIXEL_ID}"
    fi
    if [ "${MARKETING_ANALYTICS_DEBUG:-}" != "" ]; then
      echo "MARKETING_ANALYTICS_DEBUG=${MARKETING_ANALYTICS_DEBUG}"
    fi
  } > "$ENV_FILE"
fi

# Generate runtime config for Flutter Web (NOT part of flutter_service_worker RESOURCES).
# This avoids stale config caused by PWA caching of assets.
API_BASE_URL_ESC="$(js_escape "${API_BASE_URL:-}")"
API_TIMEOUT_MS_ESC="$(js_escape "${API_TIMEOUT_MS:-}")"
META_PIXEL_ID_ESC="$(js_escape "${META_PIXEL_ID:-}")"
MARKETING_ANALYTICS_DEBUG_ESC="$(js_escape "${MARKETING_ANALYTICS_DEBUG:-false}")"
SUPPORT_EMAIL_ESC="$(js_escape "${SUPPORT_EMAIL:-ventas@fulltechrd.com}")"
SUPPORT_PHONE_ESC="$(js_escape "${SUPPORT_PHONE:-829-531-9442}")"
SUPPORT_WHATSAPP_ESC="$(js_escape "${SUPPORT_WHATSAPP:-18295319442}")"
SUPPORT_HOURS_ESC="$(js_escape "${SUPPORT_HOURS:-Lunes a viernes de 9:00 a.m. a 6:00 p.m. AST}")"
cat > "$WEB_ROOT/env.js" <<EOF
// Generated at container start
window.__ENV = window.__ENV || {};
// Primary (string) values for current builds
window.API_BASE_URL = "${API_BASE_URL_ESC}";
window.API_TIMEOUT_MS = "${API_TIMEOUT_MS_ESC}";
window.META_PIXEL_ID = "${META_PIXEL_ID_ESC}";
window.MARKETING_ANALYTICS_DEBUG = "${MARKETING_ANALYTICS_DEBUG_ESC}";

// Backwards compatibility for older cached builds that expect functions:
//   __ENV.API_BASE_URL() / __ENV.API_TIMEOUT_MS()
// Also keep value mirrors for any code that reads __ENV.* as strings.
window.__ENV.API_BASE_URL_VALUE = window.API_BASE_URL;
window.__ENV.API_TIMEOUT_MS_VALUE = window.API_TIMEOUT_MS;
window.__ENV.META_PIXEL_ID_VALUE = window.META_PIXEL_ID;
window.__ENV.MARKETING_ANALYTICS_DEBUG_VALUE = window.MARKETING_ANALYTICS_DEBUG;
window.__ENV.API_BASE_URL = function () { return window.__ENV.API_BASE_URL_VALUE; };
window.__ENV.API_TIMEOUT_MS = function () { return window.__ENV.API_TIMEOUT_MS_VALUE; };
window.__ENV.META_PIXEL_ID = function () { return window.__ENV.META_PIXEL_ID_VALUE; };
window.__ENV.MARKETING_ANALYTICS_DEBUG = function () { return window.__ENV.MARKETING_ANALYTICS_DEBUG_VALUE; };

// Convenience aliases (string)
window.__ENV.API_BASE_URL_STR = window.API_BASE_URL;
window.__ENV.API_TIMEOUT_MS_STR = window.API_TIMEOUT_MS;
window.__ENV.META_PIXEL_ID_STR = window.META_PIXEL_ID;
window.__ENV.MARKETING_ANALYTICS_DEBUG_STR = window.MARKETING_ANALYTICS_DEBUG;
EOF

cat > "$WEB_ROOT/public-config.js" <<EOF
// Generated at container start
window.FULLPOS_PUBLIC_CONFIG = {
  supportEmail: "${SUPPORT_EMAIL_ESC}",
  supportPhone: "${SUPPORT_PHONE_ESC}",
  supportWhatsapp: "${SUPPORT_WHATSAPP_ESC}",
  supportHours: "${SUPPORT_HOURS_ESC}"
};
EOF

# Brotli (brotli_static) serves pre-compressed files generated at build time.
# The files above are rewritten on every container start, so any .br sibling
# would be stale and must never be served instead of them.
rm -f "$WEB_ROOT/env.js.br" "$WEB_ROOT/public-config.js.br" "$WEB_ROOT/assets/.env.br"

# Optional: same-origin reverse proxy to avoid CORS/XHR issues in browsers.
# Configure:
# - API_BASE_URL=/api
# - API_UPSTREAM_URL=https://your-api.example.com
if [ "${API_UPSTREAM_URL:-}" != "" ]; then
  escape_sed_repl() {
    # Escape '&' and delimiter '@' for safe sed replacement.
    printf '%s' "$1" | sed 's/[&@]/\\&/g'
  }

  UPSTREAM="${API_UPSTREAM_URL%/}"
  UPSTREAM_HOST="$(printf '%s' "$UPSTREAM" | sed -E 's|^https?://([^/]+).*|\1|')"
  UPSTREAM_ESC="$(escape_sed_repl "$UPSTREAM")"
  UPSTREAM_HOST_ESC="$(escape_sed_repl "$UPSTREAM_HOST")"

  cat > "$NGINX_CONF" <<'EOF'
server {
  listen 80;
  server_name _;
  client_max_body_size 64m;

  add_header Strict-Transport-Security "max-age=31536000" always;
  add_header X-Content-Type-Options "nosniff" always;
  add_header X-Frame-Options "SAMEORIGIN" always;
  add_header Referrer-Policy "strict-origin-when-cross-origin" always;

  # Public desktop updater fallback only: no external EasyPanel DNS hop.
  # Docker's embedded resolver is evaluated at request time, not image build.
  location = /desktop-updates/check {
    limit_except GET { deny all; }
    resolver 127.0.0.11 valid=30s ipv6=off;
    set $desktop_update_backend http://daleventapos_backend:4000;
    proxy_pass $desktop_update_backend/api/app-updates/check$is_args$args;
    proxy_connect_timeout 5s;
    proxy_read_timeout 15s;
    proxy_pass_request_body off;
    proxy_set_header Content-Length "";
    proxy_set_header Authorization "";
    proxy_set_header Cookie "";
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    add_header Cache-Control "no-store" always;
  }


  gzip on;
  gzip_comp_level 6;
  gzip_min_length 1024;
  gzip_vary on;
  gzip_types
    application/javascript
    application/json
    application/manifest+json
    application/wasm
    font/ttf
    image/svg+xml
    text/css
    text/javascript
    text/plain;

  # Brotli: only pre-compressed variants generated at build time (no dynamic
  # brotli CPU cost). Clients without "br" keep falling back to gzip.
  brotli_static on;
  brotli_types
    application/javascript
    application/json
    application/manifest+json
    application/octet-stream
    application/wasm
    font/otf
    font/ttf
    image/svg+xml
    text/css
    text/javascript
    text/plain;

  root /usr/share/nginx/html;
  index index.html;
  access_log /var/log/nginx/access.log main if=$fullpos_log_request;

  location = /index.html {
    add_header Cache-Control "no-cache";
  }

  location = /flutter_service_worker.js {
    add_header Cache-Control "no-cache";
  }

  location = /flutter_bootstrap.js {
    add_header Cache-Control "no-cache";
    try_files $uri =404;
  }

  location = /main.dart.js {
    add_header Cache-Control $main_dart_js_cache;
    try_files $uri =404;
  }

  # CanvasKit is served from this domain (built with --no-web-resources-cdn).
  # Its path is not content-versioned, so it must stay revalidated to avoid
  # serving a stale engine after an upgrade.
  location ^~ /canvaskit/ {
    add_header Cache-Control "no-cache";
    try_files $uri =404;
  }

  location = /manifest.json {
    add_header Cache-Control "no-cache";
    try_files $uri =404;
  }

  # Keep the local PDF renderer identical to the non-proxy configuration.
  # Module workers require a JavaScript MIME and must never receive SPA HTML.
  location ^~ /pdfjs/ {
    types { application/javascript mjs; }
    add_header Cache-Control "public, max-age=31536000, immutable";
    try_files $uri =404;
  }

  location = /robots.txt {
    default_type text/plain;
    add_header Cache-Control "public, max-age=3600";
    try_files $uri =404;
  }

  location = /sitemap.xml {
    default_type application/xml;
    add_header Cache-Control "public, max-age=3600";
    try_files $uri =404;
  }

  location = /assets/.env {
    add_header Cache-Control "no-cache";
  }

  location = /assets/.env.example {
    add_header Cache-Control "no-cache";
  }

  location = /env.js {
    add_header Cache-Control "no-cache";
  }

  location = /public-config.js {
    add_header Cache-Control "no-cache";
  }

  # Must match nginx.conf: runtime proxy setup also serves the Astro pages.
  location ~ ^/(login|precios|funciones|descargas|soporte|terminos|privacidad|recuperar|bienvenida|preparando|punto-de-venta-republica-dominicana|facturacion-electronica|software-de-facturacion)/?$ {
    add_header Cache-Control "no-cache";
    add_header Referrer-Policy "no-referrer" always;
    try_files $uri/index.html $uri /pos.html;
  }

  location = /pos.html {
    add_header Cache-Control "no-cache";
    add_header Referrer-Policy "no-referrer" always;
    add_header X-Robots-Tag "noindex, follow" always;
  }

  # Ultralight registration page. Keep it out of the Flutter SPA fallback so
  # campaigns do not download main.dart.js or CanvasKit before submitting.
  location = /registro {
    add_header Cache-Control "no-cache";
    try_files /registro/index.html =404;
  }

  location = /registro/ {
    absolute_redirect off;
    return 308 /registro;
  }

  location ^~ /registro/ {
    add_header Cache-Control "no-cache";
    try_files $uri $uri/index.html =404;
  }

  location ~* \.(js|wasm|css|ttf|png|jpg|jpeg|webp|svg)$ {
    add_header Cache-Control "public, max-age=31536000, immutable";
    try_files $uri =404;
  }

  location ~ ^/(support|contact)/?$ {
    absolute_redirect off;
    return 301 /soporte;
  }

  location ~ ^/(privacy|terms|account-deletion)$ {
    try_files /$1/index.html =404;
  }

  # Reverse proxy: /api/* -> API_UPSTREAM_URL/*
  location /api/ {
    proxy_ssl_server_name on;
    proxy_pass __UPSTREAM__/;
    proxy_http_version 1.1;
    proxy_set_header Host __UPSTREAM_HOST__;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
  }

  # Webhook del proveedor: la URL que DOSA ya tiene configurada es
  # `https://<host>/webhook/dosa` (sin `/api`). Sin este bloque nginx la
  # resolvía con `try_files` hacia el `index.html` estático, y un POST contra
  # un fichero estático responde **405 Method Not Allowed**: el evento
  # `empresa.conectada` se perdía. Se reenvía al mismo handler del backend, que
  # conserva firma HMAC, deduplicación y la bandera fail-closed.
  # La ruta canónica sigue siendo `/api/webhook/dosa`; ambas llegan al backend
  # con el mismo path (`/webhook/dosa`) y el mismo cuerpo CRUDO.
  location ^~ /webhook/ {
    proxy_ssl_server_name on;
    proxy_pass __UPSTREAM__/webhook/;
    proxy_http_version 1.1;
    proxy_set_header Host __UPSTREAM_HOST__;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
  }

  # Uploaded media generated by the API may resolve to same-origin /uploads/*
  # when requests arrive through the web proxy.
  location /uploads/ {
    proxy_ssl_server_name on;
    proxy_pass __UPSTREAM__/uploads/;
    proxy_http_version 1.1;
    proxy_set_header Host __UPSTREAM_HOST__;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
  }

  # /ecf is a Flutter route, even though the portal creates a physical /ecf directory.
  location = /ecf {
    add_header Cache-Control "no-cache";
    try_files /pos.html =404;
  }

  location = /ecf/ {
    absolute_redirect off;
    return 308 /ecf$is_args$args;
  }

  location = /ecf/certificacion {
    absolute_redirect off;
    return 308 /ecf/certificacion/$is_args$args;
  }

  location = /ecf/certificacion/ {
    try_files /ecf/certificacion/index.html =404;
  }

  location ^~ /ecf/certificacion/ {
    try_files $uri =404;
  }

  location / {
    try_files $uri $uri/ /pos.html;
  }
}
EOF

  sed -i \
    -e "s@__UPSTREAM__@${UPSTREAM_ESC}@g" \
    -e "s@__UPSTREAM_HOST__@${UPSTREAM_HOST_ESC}@g" \
    "$NGINX_CONF"
fi

exec nginx -g "daemon off;"
