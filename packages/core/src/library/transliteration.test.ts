import { describe, expect, it } from "vitest";
import {
  latinQuery,
  matchesSearchKeys,
  searchKeyPattern,
  searchKeys,
} from "./transliteration.ts";

function finds(text: string, typed: string) {
  const query = latinQuery(typed);
  return query !== null && matchesSearchKeys(searchKeys(text), query);
}

describe("transliteration", () => {
  it.each([
    ["告白气球", "gaobai"],
    ["告白气球", "gbqq"],
    ["告白气球", "qiqiu"],
    ["长江", "changjiang"],
    ["银行", "yinhang"],
    ["女孩", "nvhai"],
    ["女孩", "nühai"],
    ["西安", "xi'an"],
    ["愛情轉移", "aiqingzhuanyi"],
  ])("finds %s by the pinyin %s", (text, typed) => {
    expect(finds(text, typed)).toBe(true);
  });

  it.each([
    ["夜に駆ける", "yorunikakeru"],
    ["君の名は", "kiminonawa"],
    ["千本桜", "senbonzakura"],
    ["学校", "gakkou"],
    ["学校", "gakkō"],
    ["東京", "tokyo"],
    ["東京", "toukyou"],
    ["マッチ", "matchi"],
    ["ファンタジー", "fantaji"],
    ["ﾊﾛｰ", "haroo"],
    ["日々", "hibi"],
  ])("finds %s by the romaji %s", (text, typed) => {
    expect(finds(text, typed)).toBe(true);
  });

  it("starts only at a syllable", () => {
    expect(finds("上海", "hang")).toBe(false);
    expect(finds("上海", "hai")).toBe(true);
  });

  it("leaves Chinese-only text without romaji", () => {
    expect(searchKeys("告白气球").romaji).toBe("");
  });

  it("ignores Latin text and queries that are not Latin", () => {
    expect(searchKeys("Hello")).toEqual({ pinyin: "", romaji: "" });
    expect(latinQuery("夜曲")).toBeNull();
    expect(latinQuery("a")).toBeNull();
  });

  it("writes GLOB patterns that start at a capital", () => {
    expect(searchKeyPattern("ye")).toBe("*Y[eE]*");
    expect(searchKeyPattern("")).toBe("");
  });
});
