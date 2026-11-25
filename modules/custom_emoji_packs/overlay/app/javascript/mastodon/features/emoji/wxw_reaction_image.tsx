import { useContext, useState } from 'react';

import type { WxwReactionEmoji } from '@/mastodon/api_types/wxw_reaction';
import { Emoji } from '@/mastodon/components/emoji';
import { AnimateEmojiContext } from '@/mastodon/components/emoji/context';
import { useHovering } from '@/mastodon/hooks/useHovering';
import { autoPlayGif } from '@/mastodon/initial_state';

export const isCustomReaction = (name: string) => /^[\w+-]+(?:@.+)?$/.test(name);

export function ReactionImage({ row }: { row: WxwReactionEmoji }) {
  const [failed, setFailed] = useState('');
  const { hovering, handleMouseEnter, handleMouseLeave } = useHovering(autoPlayGif);
  const animate = useContext(AnimateEmojiContext) ?? (autoPlayGif || hovering);
  const url = (animate && row.url) || row.static_url;
  const code = isCustomReaction(row.name) ? `:${row.name}:` : row.name;
  if (!url || failed === url) return <Emoji code={code} />;

  return (
    <img
      className='emojione custom-emoji'
      src={url}
      alt={code}
      onError={() => setFailed(url)}
      onMouseEnter={handleMouseEnter}
      onMouseLeave={handleMouseLeave}
    />
  );
}
