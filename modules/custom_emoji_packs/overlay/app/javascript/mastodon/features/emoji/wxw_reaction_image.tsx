import { useCallback, useContext, useState } from 'react';

import type { WxwReactionEmoji } from '@/mastodon/api_types/wxw_reaction';
import { Emoji } from '@/mastodon/components/emoji';
import { AnimateEmojiContext } from '@/mastodon/components/emoji/context';
import { useHovering } from '@/mastodon/hooks/useHovering';
import { autoPlayGif } from '@/mastodon/initial_state';

import { PickerImage } from './wxw_picker_image';

export const isCustomReaction = (name: string) => /^[\w+-]+(?:@.+)?$/.test(name);

export function ReactionImage({ row, picker = false }: { row: WxwReactionEmoji; picker?: boolean }) {
  const [failed, setFailed] = useState('');
  const { hovering, handleMouseEnter, handleMouseLeave } = useHovering(autoPlayGif);
  const animate = useContext(AnimateEmojiContext) ?? (autoPlayGif || hovering);
  const url = (animate && row.url) || row.static_url;
  const showFallback = useCallback(() => setFailed(url ?? ''), [url]);
  const code = isCustomReaction(row.name) ? `:${row.name}:` : row.name;
  if (!url || failed === url) return <Emoji code={code} />;
  const props = {
    className: 'emojione custom-emoji', src: url, alt: code,
    onMouseEnter: handleMouseEnter,
    onMouseLeave: handleMouseLeave,
  };
  return picker ? <PickerImage {...props} onFailure={showFallback} /> : <img {...props} onError={showFallback} />;
}
