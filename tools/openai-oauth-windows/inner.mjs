import path from "node:path";
import { pathToFileURL } from "node:url";

const readArgument = (name) => {
  const index = process.argv.indexOf(name);
  if (index < 0 || index + 1 >= process.argv.length) {
    throw new Error(`Missing required argument: ${name}`);
  }
  return process.argv[index + 1];
};

const installRoot = path.resolve(readArgument("--install-root"));
const host = readArgument("--host");
const port = Number(readArgument("--port"));
const authFilePath = path.resolve(readArgument("--auth-file"));
const codexVersion = readArgument("--codex-version");
if (
  host !== "127.0.0.1" ||
  !Number.isInteger(port) ||
  port < 1 ||
  port > 65_535 ||
  !/^\d+\.\d+\.\d+$/.test(codexVersion)
) {
  throw new Error("Inner openai-oauth launch arguments are invalid.");
}

const modulePath = path.join(
  installRoot,
  "node_modules",
  "openai-oauth",
  "dist",
  "index.js",
);
const { startOpenAIOAuthServer } = await import(pathToFileURL(modulePath).href);
if (typeof startOpenAIOAuthServer !== "function") {
  throw new Error("Installed openai-oauth module is incompatible.");
}

const runningServer = await startOpenAIOAuthServer({
  authFilePath,
  codexVersion,
  headers: {
    originator: "codex_cli_rs",
    "user-agent": `codex_cli_rs/${codexVersion}`,
  },
  host,
  port,
  requestLogger: () => {},
});

let closing = false;
const shutdown = async () => {
  if (closing) {
    return;
  }
  closing = true;
  await runningServer.close();
  process.exit(0);
};

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
