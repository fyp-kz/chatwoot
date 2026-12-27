import {
  getAttribution,
  getMailbox,
  rememberAttribution,
} from '../signupHelper';

describe('signupHelper', () => {
  beforeEach(() => window.sessionStorage.clear());

  it('keeps known labels through a page without them', () => {
    rememberAttribution('?utm_source=ig&utm_term=&lang=kk&email=a%40b.kz');
    rememberAttribution('');
    expect(getAttribution()).toEqual({ utm_source: 'ig', lang: 'kk' });
  });

  it.each([
    ['a@gmail.com', 'https://mail.google.com/'],
    ['a@BK.ru', 'https://e.mail.ru/inbox/'],
    ['a@yandex.kz', 'https://mail.yandex.ru/'],
    ['a@notgmail.com', undefined],
  ])('finds a mailbox for %s', (email, url) => {
    expect(getMailbox(email)?.url).toBe(url);
  });
});
