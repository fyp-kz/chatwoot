<script setup>
import { computed, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import { DEFAULT_REDIRECT_URL } from 'dashboard/constants/globals';
import Spinner from 'shared/components/Spinner.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import AuthCard from '../../../components/AuthCard.vue';
import FormInput from '../../../components/Form/Input.vue';
import { verifyPasswordToken } from '../../../api/auth';
import { getSignupEmail } from '../../../helpers/signupHelper';

const props = defineProps({
  confirmationToken: { type: String, default: '' },
});

const router = useRouter();
const status = ref('checking');
const email = ref(getSignupEmail());
const showEmailError = ref(false);
const isEmailValid = computed(() => /^\S+@\S+\.\S+$/.test(email.value));

const confirmToken = async () => {
  status.value = 'checking';
  try {
    await verifyPasswordToken({ confirmationToken: props.confirmationToken });
    window.location = DEFAULT_REDIRECT_URL;
  } catch ({ errorCode }) {
    status.value = errorCode || 'failed';
  }
};
onMounted(confirmToken);

// Письмо отправляет экран «Проверьте почту»: там же проверка на робота и повтор.
const requestNewEmail = () => {
  showEmailError.value = !isEmailValid.value;
  if (showEmailError.value) return;
  router.push({
    name: 'auth_verify_email',
    state: { email: email.value, resend: true },
  });
};
const goToLogin = () =>
  router.push({ name: 'login', state: { email: email.value } });
</script>

<template>
  <div
    v-if="status === 'checking'"
    class="flex items-center justify-center w-full h-full min-h-screen bg-n-background"
    role="status"
  >
    <Spinner color-scheme="primary" size="" />
    <div class="ml-2 text-n-slate-11">{{ $t('CONFIRM_EMAIL') }}</div>
  </div>

  <AuthCard
    v-else-if="status === 'confirm_already'"
    :title="$t('REGISTER.CONFIRMATION.ALREADY_TITLE')"
  >
    <p class="mt-2 mb-6 text-base text-n-slate-11">
      {{ $t('REGISTER.CONFIRMATION.ALREADY_TEXT') }}
    </p>
    <NextButton
      lg
      class="w-full"
      :label="$t('LOGIN.SUBMIT')"
      @click="goToLogin"
    />
  </AuthCard>

  <AuthCard
    v-else-if="status === 'confirm_invalid'"
    :title="$t('REGISTER.CONFIRMATION.INVALID_TITLE')"
  >
    <p class="mt-2 mb-6 text-base text-n-slate-11">
      {{ $t('REGISTER.CONFIRMATION.INVALID_TEXT') }}
    </p>
    <form class="space-y-3" novalidate @submit.prevent="requestNewEmail">
      <FormInput
        v-model.trim="email"
        type="email"
        name="email"
        autocomplete="email"
        :label="$t('REGISTER.EMAIL.LABEL')"
        :placeholder="$t('REGISTER.EMAIL.PLACEHOLDER')"
        :has-error="showEmailError && !isEmailValid"
        :error-message="$t('REGISTER.EMAIL.ERROR')"
      />
      <NextButton
        lg
        type="submit"
        class="w-full"
        :label="$t('REGISTER.CONFIRMATION.NEW_EMAIL')"
      />
      <NextButton
        lg
        slate
        faded
        type="button"
        class="w-full"
        :label="$t('LOGIN.SUBMIT')"
        @click="goToLogin"
      />
    </form>
  </AuthCard>

  <AuthCard v-else :title="$t('REGISTER.CONFIRMATION.FAILED_TITLE')">
    <p class="mt-2 mb-6 text-base text-n-slate-11">
      {{ $t('REGISTER.API.ERROR_MESSAGE') }}
    </p>
    <NextButton
      lg
      class="w-full"
      :label="$t('REGISTER.CONFIRMATION.RETRY')"
      @click="confirmToken"
    />
  </AuthCard>
</template>
