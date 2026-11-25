import { describe, expect, it } from 'vitest';

import {
  ANNOUNCEMENTS_FETCH_SUCCESS,
  ANNOUNCEMENTS_REACTION_ADD_FAIL,
  ANNOUNCEMENTS_REACTION_ADD_REQUEST,
  ANNOUNCEMENTS_REACTION_UPDATE,
} from '../../actions/announcements';
import reducer from '../announcements';

const image = { url: '/wide.gif', static_url: '/wide.png' };
const empty = reducer(undefined, {
  type: ANNOUNCEMENTS_FETCH_SUCCESS,
  announcements: [{ id: '1', reactions: [] }],
});
const item = (state) => state.getIn(['items', 0, 'reactions', 0]).toJS();

describe('announcement feedback for unselected emoji packs', () => {
  it('retains image URLs from the first streaming event across count-only updates', () => {
    const update = (state, fields) => reducer(state, {
      type: ANNOUNCEMENTS_REACTION_UPDATE,
      reaction: { announcement_id: '1', name: 'wide', ...fields },
    });
    const first = update(empty, { count: 1, ...image });
    expect(item(update(first, { count: 2 }))).toEqual({ name: 'wide', count: 2, ...image });
  });

  it('renders a new optimistic custom emoji and rolls back a failed add', () => {
    const action = { id: '1', name: 'wide', image };
    const pending = reducer(empty, { ...action, type: ANNOUNCEMENTS_REACTION_ADD_REQUEST });
    expect(item(pending)).toEqual({ name: 'wide', count: 1, me: true, ...image });
    const failed = reducer(pending, { ...action, type: ANNOUNCEMENTS_REACTION_ADD_FAIL });
    expect(item(failed)).toEqual({ name: 'wide', count: 0, me: false, ...image });
  });
});
