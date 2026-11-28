import { describe, expect, it } from "vitest";
import {
  decodeStoredPassword,
  fromHex,
  genEncodedPassword,
  toHex,
} from "./salt";

describe("genEncodedPassword", () => {
  it("returns enc: prefixed hex string", () => {
    const result = genEncodedPassword("hello");
    expect(result).toMatch(/^enc:[0-9a-f]+$/);
  });
});

describe("toHex / fromHex roundtrip", () => {
  it("converts ASCII to hex and back", () => {
    const original = "Hello, World!";
    const hex = toHex(original);
    expect(fromHex(hex)).toBe(original);
  });

  it("converts empty string", () => {
    expect(toHex("")).toBe("");
    expect(fromHex("")).toBe("");
  });

  it("fromHex reconstructs simple ASCII", () => {
    expect(fromHex("48656c6c6f")).toBe("Hello");
  });
});

describe("decodeStoredPassword", () => {
  it("decodes enc-prefixed hex strings back to original", () => {
    expect(decodeStoredPassword(genEncodedPassword("mypassword"))).toBe(
      "mypassword",
    );
  });

  it("decodes hex strings back to original", () => {
    const encoded = toHex("mypassword");
    expect(decodeStoredPassword(encoded)).toBe("mypassword");
  });

  it("returns raw value when it is not valid hex", () => {
    expect(decodeStoredPassword("not-hex!")).toBe("not-hex!");
  });

  it("returns raw value for odd-length strings (not valid hex)", () => {
    expect(decodeStoredPassword("abc")).toBe("abc");
  });
});
