import { fisherYatesInPlace } from "@aonsoku/core/queue";

export {
  getMaxShuffleHistory,
  getMaxShuffleStartHistory,
  pickRandomStartIndex,
  pushToHistory,
  shuffleWithGapAvoidance,
} from "@aonsoku/core/queue";

export function shuffleSongList<T>(list: T[], index: number, isRandom = false) {
  const array = [...list];
  const firstPositionItem = array[index];

  if (!isRandom) {
    array.splice(index, 1);
  }

  fisherYatesInPlace(array);

  if (!isRandom) {
    array.unshift(firstPositionItem);
  }

  return array;
}

export function addNextSongList<T>(
  index: number,
  currentList: T[],
  newList: T[],
) {
  const firstPart = currentList.slice(0, index + 1);
  const secondPart = currentList.slice(index + 1);

  const updated = [...firstPart, ...newList, ...secondPart];

  return updated;
}
