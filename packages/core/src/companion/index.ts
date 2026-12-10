/** `@aonsoku/core/companion`: the Companion domain served to native hosts. */
export {
  COMPANION_CREDENTIAL_KEY,
  CompanionService,
  type CompanionUploadFile,
} from "./companion-service.ts";
export * from "./native.ts";
export { CompanionRpcHandlers, CompanionRpcs } from "./rpcs.ts";
