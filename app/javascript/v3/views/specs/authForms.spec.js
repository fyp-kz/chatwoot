import { mount, flushPromises } from '@vue/test-utils';
import { createStore } from 'vuex';
import { createI18n } from 'vue-i18n';
import ru from 'dashboard/i18n/locale/ru';
import en from 'dashboard/i18n/locale/en';
import Login from '../login/Index.vue';
import SignupForm from '../auth/signup/components/Signup/Form.vue';
import ResetPassword from '../auth/reset/password/Index.vue';
import { login, register, resetPassword } from '../../api/auth';

vi.mock('../../api/auth', () => ({
  login: vi.fn(),
  register: vi.fn(),
  resetPassword: vi.fn(),
}));
vi.mock('vue-router', () => ({ useRouter: () => ({ push: vi.fn() }) }));

const build = (component, { locale = 'ru', config = {} } = {}) =>
  mount(component, {
    global: {
      plugins: [
        createI18n({ legacy: false, locale, messages: { ru, en } }),
        createStore({ getters: { 'globalConfig/get': () => config } }),
      ],
      stubs: { RouterLink: { template: '<a><slot /></a>' } },
    },
  });

let wrapper;
const button = () => wrapper.find('[data-testid="submit_button"]');

beforeEach(() => {
  vi.useFakeTimers();
  vi.clearAllMocks();
  window.chatwootConfig = {};
});
afterEach(() => {
  wrapper.unmount();
  vi.useRealTimers();
});

describe('вход', () => {
  it('принимает почту с пробелами вокруг', async () => {
    login.mockResolvedValue(null);
    wrapper = build(Login);
    await wrapper.find('[name="email_address"]').setValue(' a@gmail.com ');
    await wrapper.find('form').trigger('submit');
    expect(login.mock.calls[0][0].email).toBe('a@gmail.com');
  });

  it('держит текст ошибки под полем', async () => {
    wrapper = build(Login);
    await wrapper.find('[name="email_address"]').setValue('a@gmail');
    await wrapper.find('form').trigger('submit');
    await vi.advanceTimersByTimeAsync(10000);
    expect(login).not.toHaveBeenCalled();
    expect(wrapper.find('#email_address-error').text()).toBe(
      'Проверьте адрес: он должен быть вида имя@gmail.com.'
    );
  });
});

describe('забыли пароль', () => {
  it.each([
    ['ru', 'Проверьте почту', 'Открыть почту Gmail', 'Если кабинет'],
    ['en', 'Check your email', 'Open Gmail', 'If there is an account'],
  ])('показывает экран «Проверьте почту»: %s', async (locale, ...texts) => {
    resetPassword.mockResolvedValue({ data: {} });
    wrapper = build(ResetPassword, { locale });
    await wrapper.find('[name="email_address"]').setValue('a@gmail.com');
    await wrapper.find('form').trigger('submit');
    await flushPromises();
    [...texts, 'a@gmail.com'].forEach(text =>
      expect(wrapper.text()).toContain(text)
    );

    const resend = wrapper.find('[data-testid="resend_email_button"]');
    expect(resend.element.disabled).toBe(true);
    await vi.advanceTimersByTimeAsync(60000);
    expect(resend.element.disabled).toBe(false);
    resetPassword.mockRejectedValue({
      response: { data: { message: 'Подождите 5 минут' } },
    });
    await resend.trigger('click');
    await flushPromises();
    expect(resetPassword).toHaveBeenCalledTimes(2);
    expect(wrapper.text()).toContain('Подождите 5 минут');
  });

  it('после ошибки остаётся на форме', async () => {
    resetPassword.mockRejectedValue({});
    wrapper = build(ResetPassword);
    await wrapper.find('[name="email_address"]').setValue('a@gmail.com');
    await wrapper.find('form').trigger('submit');
    await flushPromises();
    expect(wrapper.find('form').exists()).toBe(true);
    expect(button().element.disabled).toBe(false);
  });
});

describe('регистрация с капчей', () => {
  const FAILED = 'Не загрузилась проверка, что вы не робот.';
  let options;

  // Настоящий компонент hCaptcha. Загрузку он помнит на весь файл, поэтому порядок
  // проверок важен: ещё не загрузилась, загружена, сломана.
  const open = async (config = { hCaptchaSiteKey: 'key' }) => {
    wrapper = build(SignupForm, { config });
    await wrapper.find('[name="email"]').setValue('a@gmail.com');
    await wrapper.find('[name="password"]').setValue('Parol123!');
  };
  const submit = () => wrapper.find('form').trigger('submit');
  const load = async () => {
    window.hcaptcha = {
      render: vi.fn((_, opts) => {
        options = opts;
        return 'id';
      }),
      execute: vi.fn(),
      reset: vi.fn(),
      remove: vi.fn(),
      getResponse: () => 'token',
      getRespKey: () => 'ekey',
    };
    // eslint-disable-next-line no-underscore-dangle
    window._hcaptchaOnLoad();
    await flushPromises();
  };

  it('не загрузилась за 12 с: кнопка вернулась, поздняя загрузка сама ничего не отправляет', async () => {
    await open();
    await submit();
    await vi.advanceTimersByTimeAsync(11000);
    expect(button().element.disabled).toBe(true);
    await vi.advanceTimersByTimeAsync(1500);
    expect(button().element.disabled).toBe(false);
    expect(wrapper.find('[role="alert"]').text()).toContain(FAILED);

    await load();
    expect(window.hcaptcha.execute).not.toHaveBeenCalled();
    await submit();
    expect(window.hcaptcha.execute).toHaveBeenCalledTimes(1);
    options.callback();
    await flushPromises();
    expect(register).toHaveBeenCalledTimes(1);
  });

  it('загрузилась, но молчит: кнопка вернулась; открытое задание не прерываем', async () => {
    await open();
    await submit();
    await vi.advanceTimersByTimeAsync(12500);
    expect(wrapper.find('[role="alert"]').text()).toContain(FAILED);
    options.callback();
    expect(register).not.toHaveBeenCalled();

    await submit();
    options['open-callback']();
    await vi.advanceTimersByTimeAsync(60000);
    expect(wrapper.find('[role="alert"]').exists()).toBe(false);
    options.callback();
    await flushPromises();
    expect(register).toHaveBeenCalledTimes(1);
  });

  it('сломалась до нажатия: текст сразу после нажатия', async () => {
    delete window.hcaptcha;
    await open();
    await flushPromises();
    expect(wrapper.find('[role="alert"]').exists()).toBe(false);
    await submit();
    expect(button().element.disabled).toBe(false);
    expect(wrapper.find('[role="alert"]').text()).toContain(FAILED);
  });

  it('без капчи отправляет сразу', async () => {
    await open({});
    await submit();
    expect(register).toHaveBeenCalledTimes(1);
  });
});
