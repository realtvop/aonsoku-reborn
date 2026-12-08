/**
 * A tiny, side-effect-free evaluator for `${{ … }}` workflow expressions.
 *
 * Grammar: `a || b`, `a && b`, `a == b`, `a != b`, `!a`, `( … )`, string
 * (single or double quoted), number, `true`/`false`/`null` literals and
 * property paths such as `inputs.url`, `steps.fetch.outputs.audio_path` or
 * `services.apple-music-wrapper.url`. Only own properties of plain objects
 * are reachable, so prototypes cannot be read.
 *
 * Results are values, never code: they are passed to steps as data
 * (environment variables, argument arrays, JSON) and are never spliced into a
 * shell command.
 */

export type ExprContext = Record<string, unknown>;

type Token =
  | { kind: "op"; value: string }
  | { kind: "str"; value: string }
  | { kind: "num"; value: number }
  | { kind: "ident"; value: string };

export class ExpressionError extends Error {}

function tokenize(source: string): Token[] {
  const tokens: Token[] = [];
  let i = 0;
  while (i < source.length) {
    const char = source[i];
    if (/\s/.test(char)) {
      i++;
      continue;
    }
    const two = source.slice(i, i + 2);
    if (["==", "!=", "&&", "||"].includes(two)) {
      tokens.push({ kind: "op", value: two });
      i += 2;
      continue;
    }
    if ("!().[]".includes(char)) {
      tokens.push({ kind: "op", value: char });
      i++;
      continue;
    }
    if (char === "'" || char === '"') {
      let j = i + 1;
      let value = "";
      while (j < source.length && source[j] !== char) {
        if (source[j] === "\\" && j + 1 < source.length) {
          value += source[j + 1];
          j += 2;
          continue;
        }
        value += source[j];
        j++;
      }
      if (j >= source.length) throw new ExpressionError("Unterminated string");
      tokens.push({ kind: "str", value });
      i = j + 1;
      continue;
    }
    const number = /^-?\d+(\.\d+)?/.exec(source.slice(i));
    if (number) {
      tokens.push({ kind: "num", value: Number(number[0]) });
      i += number[0].length;
      continue;
    }
    const ident = /^[A-Za-z_][A-Za-z0-9_-]*/.exec(source.slice(i));
    if (ident) {
      tokens.push({ kind: "ident", value: ident[0] });
      i += ident[0].length;
      continue;
    }
    throw new ExpressionError(`Unexpected character ${JSON.stringify(char)}`);
  }
  return tokens;
}

function own(value: unknown, key: string): unknown {
  if (value === null || typeof value !== "object") return undefined;
  if (Array.isArray(value)) {
    const index = Number(key);
    return Number.isInteger(index) ? value[index] : undefined;
  }
  return Object.hasOwn(value, key)
    ? (value as Record<string, unknown>)[key]
    : undefined;
}

class Parser {
  #pos = 0;
  constructor(
    private readonly tokens: Token[],
    private readonly context: ExprContext,
  ) {}

  parse(): unknown {
    const value = this.#or();
    if (this.#pos < this.tokens.length) {
      throw new ExpressionError("Unexpected trailing tokens");
    }
    return value;
  }

  #peekOp(value: string) {
    const token = this.tokens[this.#pos];
    return token?.kind === "op" && token.value === value;
  }

  #or(): unknown {
    let left = this.#and();
    while (this.#peekOp("||")) {
      this.#pos++;
      const right = this.#and();
      left = truthy(left) ? left : right;
    }
    return left;
  }

  #and(): unknown {
    let left = this.#equality();
    while (this.#peekOp("&&")) {
      this.#pos++;
      const right = this.#equality();
      left = truthy(left) ? right : left;
    }
    return left;
  }

  #equality(): unknown {
    const left = this.#unary();
    if (this.#peekOp("==") || this.#peekOp("!=")) {
      const op = (this.tokens[this.#pos] as { value: string }).value;
      this.#pos++;
      const right = this.#unary();
      const equal = looseEqual(left, right);
      return op === "==" ? equal : !equal;
    }
    return left;
  }

  #unary(): unknown {
    if (this.#peekOp("!")) {
      this.#pos++;
      return !truthy(this.#unary());
    }
    return this.#primary();
  }

  #primary(): unknown {
    const token = this.tokens[this.#pos++];
    if (!token) throw new ExpressionError("Unexpected end of expression");
    if (token.kind === "op" && token.value === "(") {
      const value = this.#or();
      if (!this.#peekOp(")")) throw new ExpressionError("Missing )");
      this.#pos++;
      return value;
    }
    if (token.kind === "str" || token.kind === "num") return token.value;
    if (token.kind === "ident") {
      if (token.value === "true") return true;
      if (token.value === "false") return false;
      if (token.value === "null") return null;
      let value = own(this.context, token.value);
      for (;;) {
        if (this.#peekOp(".")) {
          this.#pos++;
          const next = this.tokens[this.#pos++];
          if (next?.kind !== "ident") {
            throw new ExpressionError("Expected a property name");
          }
          value = own(value, next.value);
        } else if (this.#peekOp("[")) {
          this.#pos++;
          const key = this.tokens[this.#pos++];
          if (!key || (key.kind !== "str" && key.kind !== "num")) {
            throw new ExpressionError("Expected a string or number index");
          }
          if (!this.#peekOp("]")) throw new ExpressionError("Missing ]");
          this.#pos++;
          value = own(value, String(key.value));
        } else {
          return value;
        }
      }
    }
    throw new ExpressionError(
      `Unexpected token ${JSON.stringify(token.value)}`,
    );
  }
}

function looseEqual(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (a === undefined || b === undefined) return a == null && b == null;
  if (typeof a === "boolean" || typeof b === "boolean") {
    return String(a).toLowerCase() === String(b).toLowerCase();
  }
  if (typeof a === "number" || typeof b === "number") {
    return Number(a) === Number(b);
  }
  return String(a) === String(b);
}

export function truthy(value: unknown): boolean {
  if (value === "false" || value === "0") return false;
  return Boolean(value);
}

export function evaluate(source: string, context: ExprContext): unknown {
  return new Parser(tokenize(source), context).parse();
}

const TEMPLATE = /\$\{\{([\s\S]*?)\}\}/g;

export function hasExpression(value: string): boolean {
  return /\$\{\{/.test(value);
}

/**
 * Interpolates `${{ … }}` in a string. A string that is exactly one
 * expression keeps the value's type (boolean, number, object).
 */
export function interpolate(value: string, context: ExprContext): unknown {
  const whole = /^\s*\$\{\{([\s\S]*?)\}\}\s*$/.exec(value);
  if (whole && !whole[1].includes("}}")) return evaluate(whole[1], context);
  return value.replace(TEMPLATE, (_, expr: string) => {
    const result = evaluate(expr, context);
    if (result === null || result === undefined) return "";
    return typeof result === "object" ? JSON.stringify(result) : String(result);
  });
}

/** Interpolates every string inside a `with:` value tree. */
export function interpolateDeep(value: unknown, context: ExprContext): unknown {
  if (typeof value === "string") return interpolate(value, context);
  if (Array.isArray(value)) {
    return value.map((item) => interpolateDeep(item, context));
  }
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(value)) {
      out[key] = interpolateDeep(item, context);
    }
    return out;
  }
  return value;
}

/** Evaluates a step's `if:` (with or without the `${{ }}` wrapper). */
export function evaluateCondition(
  source: string,
  context: ExprContext,
): boolean {
  const trimmed = source.trim();
  const inner = /^\$\{\{([\s\S]*)\}\}$/.exec(trimmed);
  return truthy(evaluate(inner ? inner[1] : trimmed, context));
}

/** Parses every expression in a string, throwing on syntax errors. */
export function validateTemplates(value: string) {
  for (const match of value.matchAll(TEMPLATE)) tokenizeAndParse(match[1]);
}

function tokenizeAndParse(source: string) {
  new Parser(tokenize(source), {}).parse();
}
