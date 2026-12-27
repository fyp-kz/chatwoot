import SessionStorage from 'shared/helpers/sessionStorage';

const ATTRIBUTION_KEY = 'signup_attribution';
const EMAIL_KEY = 'signup_email';
const PARAMS = [
  'utm_source',
  'utm_medium',
  'utm_campaign',
  'utm_content',
  'utm_term',
  'lang',
];

// Метки рекламы живут до закрытия вкладки: человек может уйти на вход и вернуться.
export const getAttribution = () => SessionStorage.get(ATTRIBUTION_KEY) || {};

export const rememberAttribution = (search = window.location.search) => {
  const query = new URLSearchParams(search);
  const found = PARAMS.filter(key => query.get(key)).map(key => [
    key,
    query.get(key).slice(0, 200),
  ]);
  if (!found.length) return;
  SessionStorage.set(ATTRIBUTION_KEY, {
    ...getAttribution(),
    ...Object.fromEntries(found),
  });
};

export const getSignupEmail = () => SessionStorage.get(EMAIL_KEY) || '';
export const rememberSignupEmail = email =>
  SessionStorage.set(EMAIL_KEY, email);

const MAILBOXES = [
  [/^(gmail|googlemail)\.com$/, 'Gmail', 'https://mail.google.com/'],
  [/^(mail|bk|list|inbox)\.ru$/, 'Mail.ru', 'https://e.mail.ru/inbox/'],
  [/^(ya\.ru|yandex\.[a-z.]+)$/, 'Яндекс', 'https://mail.yandex.ru/'],
];

export const getMailbox = email => {
  const domain = email.split('@').pop().toLowerCase();
  const [, name, url] = MAILBOXES.find(([test]) => test.test(domain)) || [];
  return url ? { name, url } : null;
};
