/** @typedef {'animated' | 'still'} Motion */
/** @typedef {'glass' | 'smoked'} Transparency */

const motionQuery = matchMedia('(prefers-reduced-motion: reduce)');
const transparencyQuery = matchMedia('(prefers-reduced-transparency: reduce)');

/** Live accessibility preferences. Read the getters every frame; they can change while the page is open. */
export const preferences = {
  /** @returns {Motion} */
  get motion() { return motionQuery.matches ? 'still' : 'animated'; },
  /** @returns {Transparency} */
  get transparency() { return transparencyQuery.matches ? 'smoked' : 'glass'; },
};
