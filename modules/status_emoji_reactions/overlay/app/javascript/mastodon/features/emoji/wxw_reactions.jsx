import { cloneElement, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { useIntl, FormattedMessage } from 'react-intl';
import { useDispatch, useSelector } from 'react-redux';
import { Link } from 'react-router-dom';

import { animated } from '@react-spring/web';

import { showAlertForError } from '@/mastodon/actions/alerts';
import { openModal } from '@/mastodon/actions/modal';
import { changeSetting } from '@/mastodon/actions/settings';
import api from '@/mastodon/api';
import { AnimatedNumber } from '@/mastodon/components/animated_number';
import { Avatar } from '@/mastodon/components/avatar';
import { textToEmojis } from '@/mastodon/components/emoji';
import { AnimateEmojiProvider, CustomEmojiProvider } from '@/mastodon/components/emoji/context';
import { Icon } from '@/mastodon/components/icon';
import { Popover } from '@/mastodon/components/popover';
import { initialState, me, reactionBarVisibility } from '@/mastodon/initial_state';
import EmojiPickerDropdown from '@/mastodon/features/compose/containers/emoji_picker_dropdown_container';
import AddIcon from '@/material-icons/400-24px/add.svg?react';
import SettingsIcon from '@/material-icons/400-24px/settings.svg?react';

import { emojiToUnicodeHex } from './utils';
import { isCustomReaction, ReactionImage } from './wxw_reaction_image';
import { NativePickerEmoji, nativePickerName } from './wxw_picker_emoji';
import { PickerImagesContext } from './wxw_picker_image';
import { limitTrayRows, mountReactionCategories } from './wxw_reaction_categories';
import { hasReactionRow, isRemoteReaction, localReactionName, mergeReactionRows, selectReactionRows, visibleReactionRows } from './wxw_reaction_state';
import { fetchReactionAccounts, reactionAccountsPath, updateReaction, useStatusReactions } from './wxw_reaction_store';
import { useReactionTransitions } from './wxw_reaction_transitions';
import { cachedReactionTray, expireReactionTray, loadReactionTray } from './wxw_reaction_tray';

let nativeShortcodes;
async function nativeReactionName(name) {
  if (!nativeShortcodes) {
    const entries = await import('emojibase-data/en/shortcodes/emojibase.json')
      .then((data) => data.default)
      .catch(() => undefined);
    if (entries) {
      nativeShortcodes ??= new Map(
        Object.entries(entries).map(([hex, aliases]) => [
          hex.replaceAll('-FE0F', ''),
          Array.isArray(aliases) ? aliases.find((alias) => /^[a-z]/.test(alias)) ?? aliases[0] : aliases,
        ]),
      );
    }
  }
  const hex = emojiToUnicodeHex(name).replaceAll('-FE0F', '');
  return nativeShortcodes?.get(hex) ?? hex.split('-').map((part) => 'U+' + part).join(' ');
}

function PickerItem({ row, pick }) {
  const choose = (event) => pick({ id: row.name, native: row.name, wxwRow: row }, event);
  if (!isCustomReaction(row.name)) return <NativePickerEmoji code={row.name} onClick={choose} />;
  return (
    <button type='button' className='emoji-mart-emoji emoji-mart-emoji-custom' title={row.name} aria-label={row.name} onClick={choose}>
      <ReactionImage row={row} picker />
    </button>
  );
}

function Tray({ pick }) {
  const intl = useIntl();
  const dispatch = useDispatch();
  const [tray, setTray] = useState(cachedReactionTray);
  const group = useRef(null);
  useLayoutEffect(() => limitTrayRows(group.current), [tray]);
  useEffect(() => {
    let active = true;
    const refresh = () => {
      setTray(cachedReactionTray());
      void loadReactionTray().then((items) => {
        if (active && items === cachedReactionTray()) setTray(items);
      }).catch((err) => {
        if (active) {
          setTray(cachedReactionTray());
          dispatch(showAlertForError(err));
        }
      });
    };
    refresh();
    window.addEventListener('focus', refresh);
    window.addEventListener('pageshow', refresh);
    return () => {
      active = false;
      window.removeEventListener('focus', refresh);
      window.removeEventListener('pageshow', refresh);
    };
  }, [dispatch]);
  const edit = () =>
    api()
      .post('/api/v1/wxw/emoji/reactions')
      .then((r) => {
        expireReactionTray();
        window.location.assign(r.data.edit_url);
      })
      .catch((err) => dispatch(showAlertForError(err)));
  return (
    <div className='wxw-reaction-tray'>
      <div className='wxw-reaction-tray__scroll'>
        <div ref={group} className='emoji-mart-category' role='group' aria-label={intl.formatMessage({ id: 'wxw_reactions.tray', defaultMessage: 'Emoji palette' })}>
          {tray?.map(row => <PickerItem key={row.name} row={row} pick={pick} />)}
        </div>
      </div>
      <div className='wxw-reaction-tray__settings'>
        <button
          type='button'
          onClick={edit}
          aria-label={intl.formatMessage({ id: 'wxw_reactions.edit', defaultMessage: 'Edit emoji palette' })}
        >
          <Icon id='settings' icon={SettingsIcon} />
        </button>
      </div>
    </div>
  );
}

export function rememberReaction(row) {
  return (dispatch, getState) => {
    const saved = getState().getIn(['settings', 'wxwRecentReactions']);
    const recent = saved?.toJS?.() ?? saved ?? [];
    const name = localReactionName(row);
    const { url, static_url } = getState().emojis?.custom?.[name] ?? row;
    dispatch(
      changeSetting(
        ['wxwRecentReactions'],
        [
          { name, url, static_url },
          ...recent.filter((item) => item.name !== name),
        ].slice(0, 16),
      ),
    );
  };
}

function confirmReaction(intl, dispatch, remove, onConfirm) {
  dispatch(openModal({
    modalType: 'CONFIRM',
    modalProps: {
      title: intl.formatMessage(remove
        ? { id: 'wxw_reactions.confirm_remove', defaultMessage: 'Remove your reaction?' }
        : { id: 'wxw_reactions.confirm_change', defaultMessage: 'Change your reaction?' }),
      confirm: intl.formatMessage(remove
        ? { id: 'wxw_reactions.confirm_remove_button', defaultMessage: 'Remove' }
        : { id: 'wxw_reactions.confirm_change_button', defaultMessage: 'Change' }),
      onConfirm,
    },
  }));
}

export function ReactionPicker({ onPick, trigger = undefined, title = undefined, currentReaction = undefined }) {
  const intl = useIntl();
  const dispatch = useDispatch();
  const saved = useSelector((state) => state.getIn(['settings', 'wxwRecentReactions']));
  const recent = (saved?.toJS?.() ?? saved ?? []).filter((row) => !isRemoteReaction(row));
  const [frequentHost, setFrequentHost] = useState(null);
  const pickerRef = useCallback(picker => mountReactionCategories(picker, setFrequentHost), []);
  const frequentLabel = intl.formatMessage({ id: 'emoji_button.recent', defaultMessage: 'Frequently used' });
  const catalog = useSelector((state) => state.emojis.custom);
  const handlePick = (emoji) => {
    const asset = emoji.custom && catalog[emoji.id];
    const row = emoji.wxwRow || {
      name: emoji.custom ? emoji.id : nativePickerName(emoji.native),
      url: asset?.url,
      static_url: asset?.static_url,
    };
    if (currentReaction === row.name) return;
    const apply = async () => {
      try {
        if ((await onPick(row)) !== false) dispatch(rememberReaction(row));
      } catch (error) {
        dispatch(showAlertForError(error));
      }
    };
    if (currentReaction) confirmReaction(intl, dispatch, false, apply);
    else void apply();
  };
  return (
    <EmojiPickerDropdown
      trigger={trigger}
      triggerIcon={AddIcon}
      triggerTitle={title ?? intl.formatMessage({ id: 'wxw_reactions.add', defaultMessage: 'Add a reaction' })}
      triggerClassName='status__action-bar__button wxw-reaction-add'
      pickerRef={pickerRef}
      onPickEmoji={handlePick}
      menuHeader={(pick) => (
        <PickerImagesContext.Provider value={frequentHost?.images ?? null}>
          <Tray pick={pick} />
          {frequentHost && recent.length > 0 && createPortal(
            <section className='emoji-mart-category' aria-label={frequentLabel}>
              <div className='emoji-mart-category-label'><span aria-hidden>{frequentLabel}</span></div>
              <ul className='emoji-mart-category-list'>
                {recent.map(row => <li key={row.name}><PickerItem row={row} pick={pick} /></li>)}
              </ul>
            </section>,
            frequentHost.element,
          )}
        </PickerImagesContext.Provider>
      )}
    />
  );
}

function usesDirectFavouriteButton() {
  return initialState?.meta.wxw_favourite_button !== 'tray';
}

export function StatusReactionPicker({ id, children }) {
  if (!me || reactionBarVisibility === 'never' || usesDirectFavouriteButton()) return children;
  return <FavouriteTrayTrigger id={id}>{children}</FavouriteTrayTrigger>;
}

function FavouriteTrayTrigger({ id, children }) {
  const intl = useIntl();
  const dispatch = useDispatch();
  const own = useSelector(state => state.getIn(['statuses', id, 'wxw_own_reaction']));
  const removeHeart = useSelector(state => own === '❤️' && !hasReactionRow(selectReactionRows(state, id)));
  if (removeHeart) {
    return cloneElement(children, {
      onClick: () => dispatch(updateReaction(id, { name: own }, true)).catch(error => dispatch(showAlertForError(error))),
    });
  }
  const title = own ? intl.formatMessage({ id: 'wxw_reactions.change', defaultMessage: 'Change reaction' }) : undefined;
  return <ReactionPicker trigger={children} title={title} currentReaction={own} onPick={row => dispatch(updateReaction(id, row, false))} />;
}

function ReactionChip({ id, row, toggle, open, show, style, leaving }) {
  const intl = useIntl();
  const dispatch = useDispatch();
  const [page, setPage] = useState(null);
  const [loadingMore, setLoadingMore] = useState(false);
  const [nativeName, setNativeName] = useState('');
  const [panel, setPanel] = useState(null);
  const anchor = useRef(null);
  const counter = useRef(null);
  const delay = useRef(null);
  const skipFocus = useRef(false);
  const clear = () => clearTimeout(delay.current);
  const close = useCallback((restore) => {
    clear();
    show(row.name, null);
    if (restore) {
      skipFocus.current = true;
      counter.current?.focus();
      skipFocus.current = false;
    }
  }, [row.name, show]);
  useEffect(() => () => clear(), []);
  useEffect(() => {
    if (leaving) close(false);
  }, [leaving, close]);
  useEffect(() => {
    if (open === 'list') panel?.focus({ preventScroll: true });
  }, [open, panel]);
  useEffect(() => {
    if (!open) return;
    let active = true;
    if (!isCustomReaction(row.name)) {
      void nativeReactionName(row.name).then((name) => {
        if (active) setNativeName(name);
      });
    }
    setPage(null);
    void dispatch(fetchReactionAccounts(id, row.name, row.merged))
      .then((data) => {
        if (active) setPage(data);
      })
      .catch((err) => {
        if (active) dispatch(showAlertForError(err));
      });
    return () => {
      active = false;
    };
  }, [id, row.name, row.merged, open, dispatch]);
  const peek = () => {
    clear();
    if (!open && !skipFocus.current) {
      delay.current = setTimeout(() => show(row.name, 'peek'), 250);
    }
  };
  const leave = ({ relatedTarget }) => {
    // The portaled panel can pass under a stationary pointer while it is being positioned.
    const regions = [anchor.current, panel];
    if (relatedTarget instanceof Node && regions.some(el => el?.contains(relatedTarget))) return;
    clear();
    if (open !== 'peek') return;
    delay.current = setTimeout(() => {
      if (!regions.some(el => el?.matches(':hover, :focus-within'))) close(false);
    }, 200);
  };
  const more = async () => {
    if (!page?.next_max_id || loadingMore) return;
    setLoadingMore(true);
    try {
      const { data } = await api().get(
        reactionAccountsPath(id, row.name, row.merged),
        { params: { max_id: page.next_max_id } },
      );
      setPage((old) => old === page ? { ...data, accounts: [...page.accounts, ...data.accounts] } : old);
    } catch (err) {
      dispatch(showAlertForError(err));
    } finally {
      setLoadingMore(false);
    }
  };
  const reactable = !isRemoteReaction(row) || row.match;
  const listOnly = !row.me && !reactable;
  const accountsLabel = intl.formatMessage({ id: 'wxw_reactions.accounts', defaultMessage: 'People who reacted' }) + ' ' + row.count;
  const openList = () => {
    clear();
    show(row.name, open === 'list' ? null : 'list');
  };
  return (
    <animated.span
      className={'wxw-reaction-chip' + (row.me ? ' active' : '')}
      style={style}
      inert={leaving}
      aria-hidden={leaving || undefined}
      data-reactable={reactable || undefined}
      ref={anchor}
      onMouseEnter={peek}
      onMouseLeave={leave}
      onFocus={peek}
      onBlur={leave}
    >
      <button
        type='button'
        aria-label={listOnly ? row.name + ' · ' + accountsLabel : row.me
          ? row.name + ' · ' + intl.formatMessage({ id: 'status.remove_favourite', defaultMessage: 'Remove from favorites' })
          : intl.formatMessage({ id: 'wxw_reactions.respond', defaultMessage: 'React with {emoji}' }, { emoji: localReactionName(row) })}
        aria-pressed={listOnly ? undefined : row.me}
        onClick={listOnly ? openList : () => {
          clear();
          close(false);
          toggle(row);
        }}
      >
        <ReactionImage row={row} decorative />
      </button>
      <button
        type='button'
        ref={counter}
        aria-label={accountsLabel}
        onClick={openList}
      >
        <AnimatedNumber value={row.count} />
      </button>
      {open && (
        <Popover
          isOpen
          reference={anchor.current}
          popoverElement={panel}
          placement='top-start'
          offset={4}
          onClose={(event) => close(open === 'list' && event.type === 'keyup')}
        >
          {({ props }) => (
            <div
              {...props}
              ref={setPanel}
              className='wxw-reaction-users'
              data-wxw-emoji-preview='off'
              tabIndex={-1}
              role='dialog'
              aria-label={intl.formatMessage({ id: 'wxw_reactions.accounts', defaultMessage: 'People who reacted' })}
              onMouseEnter={clear}
              onMouseLeave={leave}
              onFocus={clear}
              onClick={(e) => e.stopPropagation()}
            >
              <div className='wxw-reaction-users__emoji'>
                <ReactionImage row={row} decorative />
                <small>{isCustomReaction(row.name) ? ':' + row.name + ':' : nativeName}</small>
              </div>
              <div className='wxw-reaction-users__accounts'>
                {page?.accounts.map((a) => (
                  <a key={a.id} href={'/@' + a.acct} title={'@' + a.acct}>
                    <Avatar account={a} size={20} />
                    <CustomEmojiProvider emojis={a.emojis ?? []}>
                      <AnimateEmojiProvider as='span'>
                        {textToEmojis(a.display_name || a.acct.split('@')[0])}
                      </AnimateEmojiProvider>
                    </CustomEmojiProvider>
                  </a>
                ))}
                {open === 'list' && page?.next_max_id && (
                  <button type='button' disabled={loadingMore} onClick={more}>
                    <FormattedMessage id='wxw_reactions.more' defaultMessage='Load more' />
                  </button>
                )}
              </div>
            </div>
          )}
        </Popover>
      )}
    </animated.span>
  );
}

function useVisibleReactionRows(rows, id, detailed, merged) {
  const [order, setOrder] = useState(() => ({ id, detailed, names: [] }));
  const sameView = order.id === id && order.detailed === detailed;
  const visible = useMemo(() => visibleReactionRows(
    rows, sameView ? order.names : [], initialState?.meta.wxw_reaction_order ?? 'auto', detailed ? Infinity : 16, merged,
  ), [rows, sameView, order.names, detailed, merged]);

  if (!sameView || visible.length !== order.names.length || visible.some((row, index) => row.name !== order.names[index])) {
    setOrder({ id, detailed, names: visible.map(row => row.name) });
  }
  return visible;
}

export function StatusReactionRow(props) {
  return reactionBarVisibility === 'never' ? null : <ReactionRow {...props} />;
}

function ReactionRow({ id, acct, detailed = false, focusReactions = false, onLogin }) {
  const intl = useIntl();
  const dispatch = useDispatch();
  const [sources, anchor] = useStatusReactions(id, detailed);
  const preference = initialState?.meta.wxw_reaction_merge ?? 'auto';
  const merged = preference === 'always' || (preference === 'auto' && !detailed);
  const rows = useMemo(() => merged ? mergeReactionRows(sources) : sources, [sources, merged]);
  const own = useSelector(state => state.getIn(['statuses', id, 'wxw_own_reaction']));
  const visibleRows = useVisibleReactionRows(rows, id, detailed, merged);
  const showChips = hasReactionRow(rows);
  const showPicker = !!me && usesDirectFavouriteButton() && (showChips || reactionBarVisibility === 'always');
  const showRow = showChips || showPicker;
  const transitions = useReactionTransitions(showChips ? visibleRows : []);
  useEffect(() => {
    if (!focusReactions || !showRow) return;
    const frame = requestAnimationFrame(() => {
      anchor.current?.focus({ preventScroll: true });
      anchor.current?.scrollIntoView({ block: 'start' });
    });
    return () => cancelAnimationFrame(frame);
  }, [focusReactions, showRow, id, anchor]);
  const [preview, setPreview] = useState(null);
  const show = useCallback((key, mode) => {
    setPreview((current) => {
      if (!mode) return current?.key === key ? null : current;
      if (mode === 'peek' && current?.mode === 'list') return current;
      return { key, mode };
    });
  }, []);
  const apply = async (row) => {
    try {
      if (await dispatch(updateReaction(id, row, row.me)) && !row.me) dispatch(rememberReaction(row));
    } catch (err) {
      dispatch(showAlertForError(err));
    }
  };
  const toggle = (row) => {
    if (!me) {
      onLogin();
    } else if (!row.me && own === localReactionName(row)) {
      return;
    } else if (row.me || own) {
      confirmReaction(intl, dispatch, row.me, () => apply(row));
    } else {
      void apply(row);
    }
  };
  return (
    <div className='reactions-bar wxw-reaction-row' data-wxw-emoji-preview='off' id={detailed && showRow ? 'reactions' : undefined} ref={anchor} tabIndex={detailed && showRow ? -1 : undefined} onClick={(e) => e.stopPropagation()}>
      {transitions(({ scale }, row, { phase }) => (
        <ReactionChip
          key={row.name}
          id={id}
          row={row}
          toggle={toggle}
          open={phase !== 'leave' && preview?.key === row.name ? preview.mode : null}
          show={show}
          style={{ transform: scale.to(value => `scale(${value})`) }}
          leaving={phase === 'leave'}
        />
      ))}
      {showPicker && <ReactionPicker currentReaction={own} onPick={row => dispatch(updateReaction(id, row, false))} />}
      {visibleRows.length < rows.length && (
        <div className='wxw-reaction-more'>
          <Link to={{ pathname: `/@${acct}/${id}`, hash: '#reactions', state: { focusTarget: false } }}>
            <FormattedMessage id='wxw_reactions.more_types' defaultMessage='More!' />
          </Link>
        </div>
      )}
    </div>
  );
}
