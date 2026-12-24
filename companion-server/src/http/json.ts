import { invalidInput } from "./errors";

/** A request's JSON object body. */
export async function jsonBody(
  request: Request,
): Promise<Record<string, unknown>> {
  const text = await request.text();
  if (!text.trim()) return {};
  try {
    const parsed = JSON.parse(text);
    if (parsed && typeof parsed === "object" && !Array.isArray(parsed))
      return parsed;
  } catch {
    // fall through
  }
  throw invalidInput("Body must be a JSON object");
}
