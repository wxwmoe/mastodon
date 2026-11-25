import { useTransition } from '@react-spring/web';

export function useReactionTransitions<T extends { name: string }>(reactions: T[]) {
  return useTransition(reactions, {
    keys: reaction => reaction.name,
    from: { scale: 0 },
    enter: { scale: 1 },
    leave: { scale: 0 },
  });
}
