const fs = require("node:fs");
const http = require("node:http");

const file = process.argv[2];
const state = { port: 0, opened: 0, closed: 0, holding: 0, slow: 0 };
function save() {
  fs.writeFileSync(`${file}.tmp`, JSON.stringify(state));
  fs.renameSync(`${file}.tmp`, file);
}

const server = http.createServer((request, response) => {
  if (request.url === "/hold") {
    state.holding++;
    save();
    return;
  }
  if (request.url && request.url.startsWith("/bytes-chunked")) {
    const query = new URL(request.url, "http://127.0.0.1");
    const size = Math.max(0, Number(query.searchParams.get("size") ?? "0") || 0);
    response.writeHead(200, { "Content-Type": "application/octet-stream" });
    const chunkSize = 256;
    let remaining = size;
    while (remaining > 0) {
      const len = Math.min(chunkSize, remaining);
      response.write(Buffer.alloc(len, 0x61));
      remaining -= len;
    }
    response.end();
    return;
  }
  if (request.url && request.url.startsWith("/bytes")) {
    const query = new URL(request.url, "http://127.0.0.1");
    const size = Math.max(0, Number(query.searchParams.get("size") ?? "0") || 0);
    const body = Buffer.alloc(size, 0x61);
    response.writeHead(200, {
      "Content-Type": "application/octet-stream",
      "Content-Length": String(body.length),
    });
    response.end(body);
    return;
  }
  const respond = () => {
    response.writeHead(200, {
      "Content-Type": "application/json",
      "Set-Cookie": "fixture=private; Path=/",
      "Cache-Control": "max-age=3600",
    });
    response.end(JSON.stringify({
      authorization: request.headers.authorization ?? "",
      cookie: request.headers.cookie ?? "",
    }));
  };
  if (request.url === "/slow") {
    state.slow++;
    save();
    setTimeout(respond, 300);
  } else respond();
});
server.keepAliveTimeout = 60_000;
server.on("connection", (socket) => {
  state.opened++;
  save();
  socket.on("close", () => { state.closed++; save(); });
});
server.listen(0, "127.0.0.1", () => {
  state.port = server.address().port;
  save();
});
