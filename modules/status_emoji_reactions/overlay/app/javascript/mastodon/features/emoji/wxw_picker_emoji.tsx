import type { MouseEventHandler } from 'react';
import { useEffect, useState } from 'react';

import classNames from 'classnames';
import type { CompactEmoji } from 'emojibase';
import englishDataUrl from 'emojibase-data/en/compact.json?url';

import artwork from './emoji_map.json';
import { useEmojiAppState } from './mode';
import { emojiToInversionClassName, unicodeHexToUrl } from './normalize';
import { shouldRenderImage } from './render';
import { PickerImage } from './wxw_picker_image';

const drawings: Record<string, string> = artwork;
let englishNames: Promise<Map<string, string>> | undefined;

export function nativePickerName(code: string) {
  const presented = code + '\uFE0F';
  return drawings[presented] ? presented : code;
}

function loadEnglishNames() {
  englishNames ??= fetch(englishDataUrl)
    .then(async (response) => {
      if (!response.ok) throw new Error(String(response.status));
      const entries = (await response.json()) as CompactEmoji[];
      const names = new Map<string, string>();
      for (const entry of entries) {
        for (const item of [entry, ...(entry.skins ?? [])]) {
          names.set(item.unicode.replaceAll('\uFE0F', ''), item.label);
        }
      }
      return names;
    })
    .catch((error: unknown) => {
      englishNames = undefined;
      throw error;
    });
  return englishNames;
}

interface Props {
  code: string;
  onClick: MouseEventHandler<HTMLButtonElement>;
}

export function NativePickerImage({ code, queued = false }: { code: string; queued?: boolean }) {
  const app = useEmojiAppState();
  const hex = drawings[code];
  if (!hex || !shouldRenderImage({ type: 'unicode', code }, app.mode)) return code;

  const Image = queued ? PickerImage : 'img';
  return (
    <Image
      className={classNames('emojione', emojiToInversionClassName(code))}
      src={unicodeHexToUrl({ unicodeHex: hex, ...app })}
      alt=''
    />
  );
}

export const NativePickerEmoji = ({ code, onClick }: Props) => {
  const [label, setLabel] = useState<string>();
  useEffect(() => {
    let active = true;
    void loadEnglishNames()
      .then((names) => {
        if (active) setLabel(names.get(code.replaceAll('\uFE0F', '')));
      })
      .catch(() => undefined);
    return () => {
      active = false;
    };
  }, [code]);

  return (
    <button
      type='button'
      className='emoji-mart-emoji wxw-picker-native'
      title={label}
      aria-label={label ?? code}
      onClick={onClick}
    >
      <span aria-hidden='true'>
        <NativePickerImage code={code} queued />
      </span>
    </button>
  );
};
