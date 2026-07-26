import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import path from "node:path";

const configPath = process.env.OPENAI_OAUTH_GATEWAY_CONFIG;
if (!configPath) {
  throw new Error("OPENAI_OAUTH_GATEWAY_CONFIG is required.");
}

const config = JSON.parse(fs.readFileSync(configPath, "utf8").replace(/^\uFEFF/, ""));
const publicPort = Number(config.publicPort);
const innerPort = Number(config.innerPort);
const maxBodyBytes = Number(config.maxBodyBytes ?? 33_554_432);
const maxConcurrent = Number(config.maxConcurrent ?? 1);
if (
  typeof config.bearerSecret !== "string" ||
  config.bearerSecret.length < 32 ||
  !Number.isInteger(publicPort) ||
  publicPort < 1 ||
  publicPort > 65_535 ||
  !Number.isInteger(innerPort) ||
  innerPort < 1 ||
  innerPort > 65_535 ||
  !Number.isSafeInteger(maxBodyBytes) ||
  maxBodyBytes < 1 ||
  !Number.isSafeInteger(maxConcurrent) ||
  maxConcurrent < 1
) {
  throw new Error("Gateway configuration is invalid.");
}

const installRoot = path.dirname(path.dirname(path.resolve(configPath)));
const logRoot = path.join(installRoot, "logs");
const logPath = path.join(logRoot, "gateway.log");
fs.mkdirSync(logRoot, { recursive: true });
let inFlight = 0;

const sendJson = (response, statusCode, value) => {
  const body = Buffer.from(JSON.stringify(value));
  response.writeHead(statusCode, {
    "cache-control": "no-store",
    "content-length": body.byteLength,
    "content-type": "application/json; charset=utf-8",
  });
  response.end(body);
};

const secureEqual = (leftValue, rightValue) => {
  const left = crypto.createHash("sha256").update(leftValue).digest();
  const right = crypto.createHash("sha256").update(rightValue).digest();
  return crypto.timingSafeEqual(left, right);
};

const isAuthorized = (request) => {
  const candidate = typeof request.headers.authorization === "string"
    ? request.headers.authorization
    : "";
  return secureEqual(candidate, `Bearer ${config.bearerSecret}`);
};

const isTrustedBrowserRequest = (request) => {
  const origin = request.headers.origin;
  if (
    typeof origin === "string" &&
    !/^http:\/\/(?:127\.0\.0\.1|localhost)(?::\d+)?$/i.test(origin)
  ) {
    return false;
  }
  const fetchSite = request.headers["sec-fetch-site"];
  return (
    fetchSite === undefined ||
    fetchSite === "none" ||
    fetchSite === "same-origin" ||
    fetchSite === "same-site"
  );
};

const createUpstreamHeaders = (headers) => {
  const blocked = new Set([
    "authorization",
    "connection",
    "content-length",
    "host",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailer",
    "transfer-encoding",
    "upgrade",
  ]);
  const result = {};
  for (const [name, value] of Object.entries(headers)) {
    if (!blocked.has(name) && value !== undefined) {
      result[name] = value;
    }
  }
  return result;
};

const createDownstreamHeaders = (headers) => {
  const result = { ...headers };
  delete result.connection;
  delete result["keep-alive"];
  delete result["proxy-authenticate"];
  delete result["proxy-authorization"];
  delete result.te;
  delete result.trailer;
  delete result["transfer-encoding"];
  delete result.upgrade;
  return result;
};

const appendSanitizedEvent = (event, statusCode, durationMs, receivedBytes) => {
  const line = JSON.stringify({
    time: new Date().toISOString(),
    event,
    statusCode,
    durationMs,
    receivedBytes,
  });
  fs.appendFile(logPath, `${line}\n`, () => {});
};

const server = http.createServer((request, response) => {
  const startedAt = Date.now();
  const method = request.method ?? "GET";
  const requestPath = request.url ?? "/";

  if (method === "GET" && requestPath === "/health") {
    sendJson(response, 200, { ok: true, gateway: "protected" });
    return;
  }
  if (!isAuthorized(request)) {
    sendJson(response, 401, {
      error: { message: "Unauthorized.", type: "authentication_error" },
    });
    return;
  }
  if (!isTrustedBrowserRequest(request)) {
    sendJson(response, 403, {
      error: { message: "Browser origin is not allowed.", type: "origin_error" },
    });
    return;
  }

  const declaredLengthHeader = request.headers["content-length"];
  const declaredLength = declaredLengthHeader === undefined
    ? 0
    : Number(declaredLengthHeader);
  if (
    !Number.isFinite(declaredLength) ||
    declaredLength < 0 ||
    declaredLength > maxBodyBytes
  ) {
    sendJson(response, declaredLength > maxBodyBytes ? 413 : 400, {
      error: {
        message: declaredLength > maxBodyBytes
          ? "Request body is too large."
          : "Invalid Content-Length.",
        type: declaredLength > maxBodyBytes
          ? "request_too_large"
          : "invalid_request_error",
      },
    });
    request.resume();
    return;
  }
  if (inFlight >= maxConcurrent) {
    sendJson(response, 429, {
      error: { message: "Local gateway is busy.", type: "rate_limit_error" },
    });
    request.resume();
    return;
  }

  inFlight += 1;
  let receivedBytes = 0;
  let released = false;
  const release = (statusCode = response.statusCode || 0) => {
    if (released) {
      return;
    }
    released = true;
    inFlight = Math.max(0, inFlight - 1);
    appendSanitizedEvent(
      "request_complete",
      statusCode,
      Date.now() - startedAt,
      receivedBytes,
    );
  };

  const upstreamRequest = http.request(
    {
      headers: createUpstreamHeaders(request.headers),
      host: "127.0.0.1",
      method,
      path: requestPath,
      port: innerPort,
    },
    (upstreamResponse) => {
      response.writeHead(
        upstreamResponse.statusCode ?? 502,
        createDownstreamHeaders(upstreamResponse.headers),
      );
      upstreamResponse.pipe(response);
      upstreamResponse.once("end", () => release(upstreamResponse.statusCode));
      upstreamResponse.once("close", () => release(upstreamResponse.statusCode));
    },
  );

  upstreamRequest.once("error", () => {
    if (!response.headersSent) {
      sendJson(response, 502, {
        error: {
          message: "Local OAuth service is unavailable.",
          type: "upstream_error",
        },
      });
    } else {
      response.destroy();
    }
    release(502);
  });

  request.setTimeout(120_000, () => {
    upstreamRequest.destroy();
    if (!response.headersSent) {
      sendJson(response, 408, {
        error: { message: "Request upload timed out.", type: "timeout_error" },
      });
    }
    release(408);
  });

  request.on("data", (chunk) => {
    receivedBytes += chunk.length;
    if (receivedBytes > maxBodyBytes) {
      upstreamRequest.destroy();
      if (!response.headersSent) {
        sendJson(response, 413, {
          error: {
            message: "Request body is too large.",
            type: "request_too_large",
          },
        });
      }
      release(413);
      request.resume();
      return;
    }
    if (!upstreamRequest.write(chunk)) {
      request.pause();
    }
  });
  upstreamRequest.on("drain", () => request.resume());
  request.once("end", () => upstreamRequest.end());
  request.once("aborted", () => {
    upstreamRequest.destroy();
    release(499);
  });
  response.once("close", () => release());
});

server.requestTimeout = 0;
server.headersTimeout = 30_000;
server.listen(publicPort, "127.0.0.1");

const shutdown = () => {
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(1), 5_000).unref();
};
process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
