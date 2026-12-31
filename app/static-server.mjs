/// 供 Box 部署和同源预览使用的零依赖静态文件服务器：服务 Flutter Web 构建产物。
/// 用法：node static-server.mjs [静态目录]，默认 ./build/web；监听 $PORT。
///
/// 设置 API_UPSTREAM（例如 http://127.0.0.1:8000）时，同时把 /api/* 与 /health
/// 反向代理到后端，让页面与 API 处于同一个源，避免跨站 POST 被 portal 代理拒掉。
import http from 'node:http';
import https from 'node:https';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname, join, normalize, resolve } from 'node:path';

const root = resolve(process.argv[2] ?? 'build/web');
const port = Number(process.env.PORT ?? 8080);
const apiUpstream = process.env.API_UPSTREAM
  ? new URL(process.env.API_UPSTREAM)
  : null;

const mimeTypes = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.wasm': 'application/wasm',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.map': 'application/json',
  '.txt': 'text/plain; charset=utf-8',
};

function proxyApi(req, res) {
  if (!apiUpstream) return false;
  const target = new URL(req.url, apiUpstream);
  const transport = target.protocol === 'https:' ? https : http;
  const headers = { ...req.headers, host: target.host };
  const upstreamReq = transport.request(
    {
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || (target.protocol === 'https:' ? 443 : 80),
      method: req.method,
      path: target.pathname + target.search,
      headers,
    },
    (upstreamRes) => {
      res.writeHead(upstreamRes.statusCode ?? 502, upstreamRes.headers);
      upstreamRes.pipe(res);
    },
  );
  // SSE streams are long-lived; disable socket idle timeouts in both directions.
  upstreamReq.setTimeout(0);
  req.setTimeout(0);
  res.on('close', () => {
    if (!res.writableEnded) upstreamReq.destroy();
  });
  upstreamReq.on('error', (err) => {
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
    }
    res.end(`Bad gateway: ${err.message}`);
  });
  if (req.method === 'GET' || req.method === 'HEAD') {
    upstreamReq.end();
  } else {
    req.pipe(upstreamReq);
  }
  return true;
}

createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://localhost');
    if (
      apiUpstream &&
      (url.pathname === '/health' ||
        url.pathname === '/api' ||
        url.pathname.startsWith('/api/'))
    ) {
      proxyApi(req, res);
      return;
    }

    let pathname = decodeURIComponent(url.pathname);
    if (pathname.endsWith('/')) pathname += 'index.html';
    const file = normalize(join(root, pathname));
    if (!file.startsWith(root + '/') && file !== root) throw new Error('forbidden');
    const body = await readFile(file);
    res.writeHead(200, {
      'content-type': mimeTypes[extname(file).toLowerCase()] ?? 'application/octet-stream',
      'cache-control': 'no-cache',
    });
    res.end(body);
  } catch {
    // Flutter Web SPA：未知路径回退到 index.html
    try {
      const body = await readFile(join(root, 'index.html'));
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      res.end(body);
    } catch {
      res.writeHead(404, { 'content-type': 'text/plain; charset=utf-8' });
      res.end('Not Found');
    }
  }
}).listen(port, '0.0.0.0', () => {
  console.log(`static server listening on :${port}, serving ${root}`);
});
