import pkg from "../package.json";

/** The server's version, from `package.json`; plugins match it in `engines`. */
export const SERVER_VERSION: string = pkg.version;

/** The stdio protocol this server speaks to plugins (`protocolVersion`). */
export const PLUGIN_PROTOCOL_VERSION = 1;

/** Sent to GitHub, which asks every API client for a User-Agent. */
export const USER_AGENT = `aonsoku-companion/${SERVER_VERSION}`;
