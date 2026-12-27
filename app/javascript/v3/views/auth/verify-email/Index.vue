<script setup>
import { ref, computed, onMounted } from 'vue';
import { useI18n } from 'vue-i18n';
import { useRouter } from 'vue-router';
import { useStore } from 'vuex';
import { useIntervalFn } from '@vueuse/core';
import VueHcaptcha from '@hcaptcha/vue3-hcaptcha';
import NextButton from 'dashboard/components-next/button/Button.vue';
import AuthCard from '../../../components/AuthCard.vue';
import { resendConfirmation } from '../../../api/auth';
import { getMailbox, rememberSignupEmail } from '../../../helpers/signupHelper';

const props = defineProps({
  email: {
    type: String,
    default: '',
  },
});

const RESEND_PAUSE = 60;

const { t } = useI18n();
const router = useRouter();
const store = useStore();

const globalConfig = computed(() => store.getters['globalConfig/get']);
const mailbox = computed(() => getMailbox(props.email));
const isResendingEmail = ref(false);
const notice = ref(null); // { text, isError }
const secondsLeft = ref(window.history.state?.justSent ? RESEND_PAUSE : 0);
const hCaptcha = ref(null);
let captchaToken = '';

useIntervalFn(() => {
  if (secondsLeft.value) secondsLeft.value -= 1;
}, 1000);

const performResend = async () => {
  isResendingEmail.value = true;
  notice.value = null;
  try {
    await resendConfirmation({
      email: props.email,
      hCaptchaClientResponse: captchaToken,
    });
    secondsLeft.value = RESEND_PAUSE;
    notice.value = { text: t('REGISTER.VERIFY_EMAIL.RESEND_SUCCESS') };
  } catch ({ response }) {
    notice.value = {
      text: response?.data?.message || t('REGISTER.VERIFY_EMAIL.RESEND_ERROR'),
      isError: true,
    };
  } finally {
    isResendingEmail.value = false;
    captchaToken = '';
    if (globalConfig.value.hCaptchaSiteKey) {
      hCaptcha.value.reset();
    }
  }
};

const handleResendEmail = () => {
  if (isResendingEmail.value) return;
  if (globalConfig.value.hCaptchaSiteKey) {
    hCaptcha.value.execute();
  } else {
    performResend();
  }
};

const onCaptchaVerified = token => {
  captchaToken = token;
  performResend();
};

const onCaptchaError = () => {
  isResendingEmail.value = false;
  captchaToken = '';
  hCaptcha.value.reset();
};

onMounted(() => {
  if (!props.email) {
    router.replace({ name: 'login' });
    return;
  }
  rememberSignupEmail(props.email);
  // Пришли со старой ссылки за новым письмом. Перезагрузка не должна слать его снова.
  if (window.history.state?.resend) {
    window.history.replaceState({ ...window.history.state, resend: false }, '');
    handleResendEmail();
  }
});
</script>

<template>
  <AuthCard :title="$t('REGISTER.VERIFY_EMAIL.TITLE')">
    <p class="mt-2 text-base text-n-slate-11">
      {{ $t('REGISTER.VERIFY_EMAIL.SENT_TO') }}
      <b class="block font-semibold break-all text-n-slate-12">{{ email }}</b>
    </p>
    <p class="mt-2 text-base text-n-slate-11">
      {{ $t('REGISTER.VERIFY_EMAIL.WHAT_TO_DO') }}
    </p>
    <div class="mt-6 space-y-3">
      <a
        v-if="mailbox"
        :href="mailbox.url"
        target="_blank"
        rel="noopener noreferrer"
        class="flex items-center justify-center w-full h-12 text-base font-medium text-white rounded-lg bg-n-brand hover:brightness-110"
      >
        {{ $t('REGISTER.VERIFY_EMAIL.OPEN_MAILBOX', { name: mailbox.name }) }}
      </a>
      <VueHcaptcha
        v-if="globalConfig.hCaptchaSiteKey"
        ref="hCaptcha"
        size="invisible"
        :sitekey="globalConfig.hCaptchaSiteKey"
        @verify="onCaptchaVerified"
        @error="onCaptchaError"
        @expired="onCaptchaError"
        @challenge-expired="onCaptchaError"
        @closed="onCaptchaError"
      />
      <p class="text-sm text-n-slate-11">
        {{ $t('REGISTER.VERIFY_EMAIL.SPAM_HINT') }}
      </p>
      <NextButton
        lg
        slate
        faded
        type="button"
        data-testid="resend_email_button"
        class="w-full"
        :label="
          secondsLeft
            ? $t('REGISTER.VERIFY_EMAIL.RESEND_IN', { seconds: secondsLeft })
            : $t('REGISTER.VERIFY_EMAIL.RESEND')
        "
        :disabled="secondsLeft > 0"
        :is-loading="isResendingEmail"
        @click="handleResendEmail"
      />
      <p
        role="status"
        class="text-sm empty:hidden"
        :class="notice?.isError ? 'text-n-ruby-11' : 'text-n-teal-11'"
      >
        {{ notice?.text }}
      </p>
    </div>
    <div class="flex flex-wrap mt-4 text-sm gap-x-6">
      <router-link
        class="inline-flex items-center min-h-11 text-link"
        :to="{ name: 'auth_signup', state: { email } }"
      >
        {{ $t('REGISTER.VERIFY_EMAIL.WRONG_EMAIL') }}
      </router-link>
      <router-link
        class="inline-flex items-center min-h-11 text-link"
        :to="{ name: 'login', state: { email } }"
      >
        {{ $t('REGISTER.VERIFY_EMAIL.ALREADY_CONFIRMED') }}
      </router-link>
    </div>
  </AuthCard>
</template>
