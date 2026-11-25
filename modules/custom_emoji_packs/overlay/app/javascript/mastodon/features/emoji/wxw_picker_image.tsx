import { createContext, useCallback, useContext } from 'react';
import type { ComponentPropsWithoutRef } from 'react';

interface PickerImages {
  watch: (image: HTMLImageElement, failed?: () => void) => () => void;
}

export const PickerImagesContext = createContext<PickerImages | null>(null);

export function PickerImage({ src, onFailure, ...props }: ComponentPropsWithoutRef<'img'> & { onFailure?: () => void }) {
  const loader = useContext(PickerImagesContext);
  const ref = useCallback((image: HTMLImageElement | null) => {
    return image && src ? loader?.watch(image, onFailure) : undefined;
  }, [loader, src, onFailure]);

  return <img {...props} ref={ref} data-src={src} />;
}
