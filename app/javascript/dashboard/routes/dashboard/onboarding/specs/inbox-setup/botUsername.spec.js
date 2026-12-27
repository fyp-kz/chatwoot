import { suggestBotUsername } from '../../inbox-setup/botUsername';

describe('suggestBotUsername', () => {
  it.each([
    ['Гүлзар цветы', 'gulzar_tsvety_7_bot'],
    ['  1001 Мелочь! ', 'meloch_7_bot'],
    ['№ 1', 'shop_7_bot'],
    ['Очень длинное название магазина', 'ochen_dlinnoe_nazv_7_bot'],
  ])('%s', (name, username) => {
    expect(suggestBotUsername(name, 7)).toBe(username);
    expect(username).toMatch(/^[a-z][a-z0-9_]{1,28}bot$/);
  });
});
