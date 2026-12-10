import type { ContentfulStatusCode } from "hono/utils/http-status";

export type ErrorCode =
  | "INVALID_INPUT"
  | "UNAUTHORIZED"
  | "FORBIDDEN"
  | "NOT_FOUND"
  | "CONFLICT"
  | "MODULE_DISABLED"
  | "READ_ONLY"
  | "PROVIDER_UNAVAILABLE"
  | "SERVICE_UNAVAILABLE"
  | "SHELL_STEPS_DISABLED"
  | "TAGS_UNAVAILABLE"
  | "UPSTREAM_ERROR"
  | "RANGE_NOT_SATISFIABLE"
  | "TIMEOUT"
  | "RATE_LIMITED"
  | "PAYLOAD_TOO_LARGE"
  | "INCOMPATIBLE_PLUGIN"
  | "INTEGRITY_MISMATCH"
  | "PLUGIN_BUSY"
  | "INSTALL_DISABLED"
  | "INVALID_WORKFLOW"
  | "WORKFLOW_ID_TAKEN"
  | "WORKFLOW_BUSY"
  | "SHUTTING_DOWN"
  | "INTERNAL";

export class ApiError extends Error {
  constructor(
    readonly status: ContentfulStatusCode,
    readonly code: ErrorCode,
    message: string,
    readonly details: Record<string, unknown> = {},
    /** Extra response headers, such as `Retry-After`. */
    readonly headers: Record<string, string> = {},
  ) {
    super(message);
  }

  toBody() {
    return {
      error: { code: this.code, message: this.message, details: this.details },
    };
  }
}

export const invalidInput = (
  message: string,
  details: Record<string, unknown> = {},
) => new ApiError(400, "INVALID_INPUT", message, details);

export const notFound = (message: string) =>
  new ApiError(404, "NOT_FOUND", message);

export const conflict = (
  message: string,
  details: Record<string, unknown> = {},
) => new ApiError(409, "CONFLICT", message, details);

export function errorMessage(error: unknown): string {
  if (error instanceof Error) return error.message;
  return String(error);
}
