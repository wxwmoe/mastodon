import { useEffect } from 'react';

import type { Map as ImmutableMap } from 'immutable';

import { changeSetting } from '@/mastodon/actions/settings';
import {
  useAppDispatch,
  useAppSelector,
} from '@/mastodon/store/typed_functions';

import pickerData from './emoji_data.json';

const legacyPrefix = 'wxw-unicode-';
interface PickerEntry {
  b?: string;
  unified?: string;
  skin_variations?: Record<string, { unified: string }>;
}

// Emoji Mart expands its shared dataset in place when the first picker opens.
function mergeLegacyCounters(counters: ImmutableMap<string, number>) {
  const ids = new Map<string, string>();
  for (const [id, entry] of Object.entries<PickerEntry>(pickerData.emojis)) {
    for (const hex of [
      entry.b ?? entry.unified,
      ...Object.values(entry.skin_variations ?? {}).map((skin) => skin.unified),
    ]) {
      if (hex) ids.set(hex.toLowerCase().replaceAll('-fe0f', ''), id);
    }
  }

  return counters.withMutations((merged) => {
    counters.forEach((count, key) => {
      if (!key.startsWith(legacyPrefix)) return;
      const id = ids.get(
        key.slice(legacyPrefix.length).replaceAll('-fe0f', ''),
      );
      merged.delete(key);
      if (id) merged.update(id, 0, (total) => total + count);
    });
  });
}

export function useRepairEmojiUsage() {
  const dispatch = useAppDispatch();
  const counters = useAppSelector(
    (state) =>
      state.settings.get('frequentlyUsedEmojis') as
        | ImmutableMap<string, number>
        | undefined,
  );
  const repairing =
    counters?.keySeq().some((key) => key.startsWith(legacyPrefix)) ?? false;
  useEffect(() => {
    if (repairing && counters)
      dispatch(
        changeSetting(['frequentlyUsedEmojis'], mergeLegacyCounters(counters)),
      );
  }, [dispatch, counters, repairing]);

  return repairing;
}
