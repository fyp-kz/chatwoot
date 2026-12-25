<script setup>
import { ref, computed, reactive, watch, nextTick } from 'vue';
import { useVuelidate } from '@vuelidate/core';
import { required, minLength, email } from '@vuelidate/validators';
import { useStore } from 'vuex';
import { useTimeoutFn } from '@vueuse/core';
import { useI18n } from 'vue-i18n';
import { useRouter } from 'vue-router';
import VueHcaptcha from '@hcaptcha/vue3-hcaptcha';
import FormInput from '../../../../../components/Form/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import PasswordRequirements from './PasswordRequirements.vue';
import { isValidPassword } from 'shared/helpers/Validators';
import GoogleOAuthButton from '../../../../../components/GoogleOauth/Button.vue';
import { register } from '../../../../../api/auth';
import { rememberSignupEmail } from '../../../../../helpers/signupHelper';

const MIN_PASSWORD_LENGTH = 6;
const CAPTCHA_WAIT = 12000;
// К какому полю относится ошибка сервера; остальные показываем у кнопки.
const ERROR_FIELDS = {
  email_taken: 'email',
  email_invalid: 'email',
  email_disposable: 'email',
  weak_password: 'password',
};

const store = useStore();
const { t } = useI18n();
const router = useRouter();

const hCaptcha = ref(null);
const form = ref(null);
const serverError = ref(null); // { code, field, message }
const isSignupInProgress = ref(false);
let captchaState = 'loading'; // loading | ready | failed

const credentials = reactive({
  email: window.history.state?.email || '',
  password: '',
  hCaptchaClientResponse: '',
});

const rules = {
  credentials: {
    email: { required, email },
    password: {
      required,
      isValidPassword,
      minLength: minLength(MIN_PASSWORD_LENGTH),
    },
  },
};

const v$ = useVuelidate(rules, { credentials });

const globalConfig = computed(() => store.getters['globalConfig/get']);

const termsLink = computed(() =>
  t('REGISTER.TERMS_ACCEPT')
    .replace('https://www.chatwoot.com/terms', globalConfig.value.termsURL)
    .replace(
      'https://www.chatwoot.com/privacy-policy',
      globalConfig.value.privacyURL
    )
);

const allowedLoginMethods = computed(
  () => window.chatwootConfig.allowedLoginMethods || ['email']
);

const showGoogleOAuth = computed(
  () =>
    allowedLoginMethods.value.includes('google_oauth') &&
    Boolean(window.chatwootConfig.googleOAuthClientId)
);

const errorFor = field =>
  serverError.value?.field === field ? serverError.value.message : '';

const emailError = computed(() => {
  if (errorFor('email')) return errorFor('email');
  if (!v$.value.credentials.email.$error) return '';
  return credentials.email
    ? t('REGISTER.EMAIL.ERROR')
    : t('REGISTER.EMAIL.REQUIRED');
});

const passwordError = computed(() => {
  if (errorFor('password')) return errorFor('password');
  if (!v$.value.credentials.password.$error) return '';
  return credentials.password
    ? t('REGISTER.PASSWORD.INCOMPLETE')
    : t('REGISTER.PASSWORD.REQUIRED');
});

// Человек правит поле: старая ошибка сервера к нему больше не относится.
watch(
  () => credentials.email,
  () => {
    if (serverError.value?.field !== 'password') serverError.value = null;
  }
);
watch(
  () => credentials.password,
  () => {
    if (serverError.value?.field !== 'email') serverError.value = null;
  }
);

const focusFirstError = async () => {
  await nextTick();
  form.value?.querySelector('[aria-invalid="true"]')?.focus();
};

const showServerError = ({ errorCode, message }) => {
  serverError.value = {
    code: errorCode,
    field: ERROR_FIELDS[errorCode] || '',
    // Без кода это обрыв связи или сбой: техническая строка человеку не поможет.
    message: errorCode ? message : t('REGISTER.API.ERROR_MESSAGE'),
  };
  focusFirstError();
};

const performRegistration = async () => {
  isSignupInProgress.value = true;
  try {
    await register(credentials);
    rememberSignupEmail(credentials.email);
    router.push({
      name: 'auth_verify_email',
      state: { email: credentials.email, justSent: true },
    });
  } catch (error) {
    if (globalConfig.value.hCaptchaSiteKey) {
      hCaptcha.value.reset();
      credentials.hCaptchaClientResponse = '';
    }
    showServerError(error);
  } finally {
    isSignupInProgress.value = false;
  }
};

const showCaptchaError = () => {
  isSignupInProgress.value = false;
  credentials.hCaptchaClientResponse = '';
  serverError.value = { field: '', message: t('REGISTER.API.CAPTCHA_ERROR') };
};

// Ждём только загрузку и ответ hCaptcha: открытое задание человек решает без спешки.
const { start: startCaptchaWait, stop: stopCaptchaWait } = useTimeoutFn(
  () => {
    showCaptchaError();
    if (captchaState === 'ready') hCaptcha.value.reset();
  },
  CAPTCHA_WAIT,
  { immediate: false }
);

const runCaptcha = () => {
  if (captchaState === 'failed') {
    showCaptchaError();
    return;
  }
  startCaptchaWait();
  if (captchaState === 'ready') hCaptcha.value.execute();
};

const submit = () => {
  if (isSignupInProgress.value) return;
  serverError.value = null;
  v$.value.$touch();
  if (v$.value.$invalid) {
    focusFirstError();
    return;
  }
  isSignupInProgress.value = true;
  if (globalConfig.value.hCaptchaSiteKey) {
    runCaptcha();
  } else {
    performRegistration();
  }
};

const onCaptchaRendered = () => {
  captchaState = 'ready';
  if (isSignupInProgress.value) hCaptcha.value.execute();
};

const onRecaptchaVerified = token => {
  stopCaptchaWait();
  // Ответ пришёл после отказа: без нового нажатия кабинет не создаём.
  if (!isSignupInProgress.value) return;
  credentials.hCaptchaClientResponse = token;
  performRegistration();
};

// Компонент капчи после ошибки сбрасывает себя сам.
const onCaptchaError = code => {
  stopCaptchaWait();
  if (captchaState === 'loading') captchaState = 'failed';
  if (!isSignupInProgress.value) return;
  // Человек сам закрыл задание или не успел: это не сбой загрузки.
  if (['challenge-closed', 'challenge-expired'].includes(code)) {
    isSignupInProgress.value = false;
  } else {
    showCaptchaError();
  }
};

const onCaptchaClosed = () => {
  stopCaptchaWait();
  isSignupInProgress.value = false;
  credentials.hCaptchaClientResponse = '';
  hCaptcha.value.reset();
};
</script>

<template>
  <div class="flex-1">
    <form ref="form" class="space-y-4" novalidate @submit.prevent="submit">
      <div>
        <FormInput
          v-model.trim="credentials.email"
          type="email"
          name="email"
          autocomplete="email"
          :label="$t('REGISTER.EMAIL.LABEL')"
          :placeholder="$t('REGISTER.EMAIL.PLACEHOLDER')"
          :has-error="Boolean(emailError)"
          :error-message="emailError"
          @blur="credentials.email && v$.credentials.email.$touch()"
        />
        <div
          v-if="serverError?.code === 'email_taken'"
          class="flex gap-3 mt-1 text-sm"
        >
          <router-link
            class="inline-flex items-center min-h-11 pr-2 text-link"
            :to="{ name: 'login', state: { email: credentials.email } }"
          >
            {{ $t('LOGIN.SUBMIT') }}
          </router-link>
          <router-link
            class="inline-flex items-center min-h-11 px-2 text-link"
            :to="{
              name: 'auth_reset_password',
              state: { email: credentials.email },
            }"
          >
            {{ $t('LOGIN.FORGOT_PASSWORD') }}
          </router-link>
        </div>
      </div>
      <div class="space-y-2">
        <FormInput
          v-model="credentials.password"
          type="password"
          name="password"
          autocomplete="new-password"
          :label="$t('REGISTER.PASSWORD.LABEL')"
          :placeholder="$t('REGISTER.PASSWORD.PLACEHOLDER')"
          :has-error="Boolean(passwordError)"
          :error-message="passwordError"
        />
        <PasswordRequirements
          :password="credentials.password"
          :show-missing="v$.credentials.password.$error"
        />
      </div>
      <VueHcaptcha
        v-if="globalConfig.hCaptchaSiteKey"
        ref="hCaptcha"
        size="invisible"
        :sitekey="globalConfig.hCaptchaSiteKey"
        @verify="onRecaptchaVerified"
        @rendered="onCaptchaRendered"
        @opened="stopCaptchaWait"
        @error="onCaptchaError"
        @expired="onCaptchaClosed"
        @challenge-expired="onCaptchaClosed"
        @closed="onCaptchaClosed"
      />
      <div
        v-if="serverError && !serverError.field"
        role="alert"
        class="p-3 text-sm rounded-lg bg-n-ruby-3 text-n-ruby-11"
      >
        {{ serverError.message }}
      </div>
      <NextButton
        lg
        type="submit"
        data-testid="submit_button"
        class="w-full font-medium"
        :label="$t('REGISTER.SUBMIT')"
        :disabled="isSignupInProgress"
        :is-loading="isSignupInProgress"
      />
    </form>
    <GoogleOAuthButton v-if="showGoogleOAuth" class="mt-3">
      {{ $t('REGISTER.OAUTH.GOOGLE_SIGNUP') }}
    </GoogleOAuthButton>
    <p
      class="text-sm mt-5 mb-0 text-n-slate-11 [&>a]:text-n-blue-10 [&>a]:font-medium [&>a]:hover:text-n-blue-11"
      v-html="termsLink"
    />
  </div>
</template>
