import { describe, expect, it } from "vitest";
import { AlbumsFilters, albumsFilterValues } from "./albumsFilter";

describe("albumsFilterValues", () => {
  it("has an entry for each AlbumsFilters value", () => {
    const filterKeys = Object.values(AlbumsFilters);
    const configKeys = albumsFilterValues.map((v) => v.key);
    expect(configKeys.sort()).toEqual(filterKeys.sort());
  });
});
