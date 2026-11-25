import type { FC, FocusEvent, KeyboardEvent, MouseEvent } from 'react';
import { useCallback, useId, useState } from 'react';
import { useIntl } from 'react-intl';

import { Popover } from '@/mastodon/components/popover';

import { NativePickerImage } from './wxw_picker_emoji';

const tones = ['✊', '✊🏻', '✊🏼', '✊🏽', '✊🏾', '✊🏿'];

interface Props {
  active: boolean;
  modifier: number;
  onOpen: () => void;
  onClose: () => void;
  onChange: (modifier: number) => void;
}

export const ReactionSkinTones: FC<Props> = ({ active, modifier, onOpen, onClose, onChange }) => {
  const intl = useIntl();
  const id = useId();
  const [trigger, setTrigger] = useState<HTMLButtonElement | null>(null);
  const label = intl.formatMessage({ id: 'wxw_reactions.skin_tone', defaultMessage: 'Skin tone' });
  const close = useCallback(() => {
    onClose();
    trigger?.focus({ preventScroll: true });
  }, [onClose, trigger]);
  const focusSelected = useCallback((button: HTMLButtonElement | null) => {
    button?.focus({ preventScroll: true });
  }, []);
  const handleKeyUp = useCallback((event: KeyboardEvent<HTMLButtonElement>) => {
    if (active && event.key === 'Escape') {
      event.stopPropagation();
      close();
    }
  }, [active, close]);
  const handleBlur = useCallback((event: FocusEvent<HTMLDivElement>) => {
    if (event.relatedTarget !== trigger && !event.currentTarget.contains(event.relatedTarget)) onClose();
  }, [onClose, trigger]);
  const handlePick = useCallback((event: MouseEvent<HTMLButtonElement>) => {
    onChange(Number(event.currentTarget.value));
    close();
  }, [onChange, close]);

  return (
    <>
      <button
        type='button'
        ref={setTrigger}
        className='wxw-reaction-tone-trigger'
        aria-label={label}
        title={label}
        aria-expanded={active}
        aria-haspopup='dialog'
        aria-controls={active ? id : undefined}
        onClick={active ? onClose : onOpen}
        onKeyUp={handleKeyUp}
      >
        <NativePickerImage code={tones[modifier - 1] ?? '✊'} />
      </button>
      <Popover
        isOpen={active}
        reference={trigger}
        container={trigger?.closest<HTMLElement>('.dropdown-animation')}
        placement='bottom-end'
        offset={4}
        onClose={onClose}
      >
        {({ props }) => (
          <div
            {...props}
            id={id}
            className='wxw-reaction-tones'
            role='dialog'
            aria-label={label}
            onBlur={handleBlur}
          >
            {tones.map((code, index) => {
              const tone = index + 1;
              const name = intl.formatMessage({
                id: 'wxw_reactions.skin_tone_name',
                defaultMessage: '{tone, select, 1 {Default} 2 {Light} 3 {Medium-light} 4 {Medium} 5 {Medium-dark} other {Dark}}',
              }, { tone });
              return (
                <button
                  type='button'
                  key={code}
                  ref={tone === modifier ? focusSelected : undefined}
                  value={tone}
                  aria-label={name}
                  title={name}
                  aria-pressed={tone === modifier}
                  onClick={handlePick}
                  onKeyUp={handleKeyUp}
                >
                  <NativePickerImage code={code} />
                </button>
              );
            })}
          </div>
        )}
      </Popover>
    </>
  );
};
