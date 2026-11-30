import type { ReactNode } from 'react';
import { defineMessage, FormattedMessage } from 'react-intl';
import { Link } from 'react-router-dom';

import type { WxwReactionEmoji } from '@/mastodon/api_types/wxw_reaction';
import { ReactionImage } from './wxw_reaction_image';

export const singleReactionMessage = defineMessage({
  id: 'wxw_reactions.notification',
  defaultMessage: '{name} reacted to your {private, select, yes {private mention} other {post}} with {emoji}',
});

export function ReactionLabel({ name, reaction, direct = false }: { name: ReactNode; reaction: WxwReactionEmoji; direct?: boolean }) {
  return <FormattedMessage {...singleReactionMessage} values={{
    name, private: direct ? 'yes' : 'no',
    emoji: <span className='wxw-notification-reactions'><ReactionImage row={reaction} /></span>,
  }} />;
}

export function ReactionGroupLabel({ name, total, href, mixed, direct }: {
  name: ReactNode; total: number; href?: string; mixed: boolean; direct: boolean;
}) {
  return <FormattedMessage
    id='wxw_reactions.notification_group'
    defaultMessage='{name} and <a>{count, plural, one {# other} other {# others}}</a> {mixed, select, yes {liked or reacted to} other {reacted to}} your {private, select, yes {private mention} other {post}}'
    values={{
      name, count: total - 1, mixed: mixed ? 'yes' : 'no', private: direct ? 'yes' : 'no',
      a: chunks => href ? <Link to={href}>{chunks}</Link> : chunks,
    }}
  />;
}
