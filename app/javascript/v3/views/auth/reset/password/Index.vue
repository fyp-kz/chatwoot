<script>
import { ref } from 'vue';
import { useIntervalFn } from '@vueuse/core';
import { useVuelidate } from '@vuelidate/core';
import { useAlert } from 'dashboard/composables';
import { required, minLength, email } from '@vuelidate/validators';
import { useBranding } from 'shared/composables/useBranding';
import AuthCard from '../../../../components/AuthCard.vue';
import FormInput from '../../../../components/Form/Input.vue';
import { resetPassword } from '../../../../api/auth';
import { getMailbox } from '../../../../helpers/signupHelper';
import NextButton from 'dashboard/components-next/button/Button.vue';

const RESEND_PAUSE = 60;

export default {
  components: { AuthCard, FormInput, NextButton },
  setup() {
    const { replaceInstallationName } = useBranding();
    const secondsLeft = ref(0);
    useIntervalFn(() => {
      if (secondsLeft.value) secondsLeft.value -= 1;
    }, 1000);
    return { v$: useVuelidate(), replaceInstallationName, secondsLeft };
  },
  data() {
    return {
      credentials: { email: window.history.state?.email || '' },
      resetPassword: {
        showLoading: false,
      },
      isSent: false,
      notice: null, // { text, isError }
    };
  },
  validations() {
    return {
      credentials: {
        email: {
          required,
          email,
          minLength: minLength(4),
        },
      },
    };
  },
  computed: {
    mailbox() {
      return getMailbox(this.credentials.email);
    },
  },
  methods: {
    submit() {
      if (this.resetPassword.showLoading) return;
      this.resetPassword.showLoading = true;
      this.notice = null;
      resetPassword(this.credentials)
        .then(() => {
          if (this.isSent) {
            this.notice = {
              text: this.$t('REGISTER.VERIFY_EMAIL.RESEND_SUCCESS'),
            };
          }
          this.isSent = true;
          this.secondsLeft = RESEND_PAUSE;
        })
        .catch(error => {
          let errorMessage = this.$t('RESET_PASSWORD.API.ERROR_MESSAGE');
          if (error?.response?.data?.message) {
            errorMessage = error.response.data.message;
          }
          if (this.isSent) {
            this.notice = { text: errorMessage, isError: true };
          } else {
            useAlert(errorMessage);
          }
        })
        .finally(() => {
          this.resetPassword.showLoading = false;
        });
    },
  },
};
</script>

<template>
  <AuthCard v-if="isSent" :title="$t('REGISTER.VERIFY_EMAIL.TITLE')">
    <p role="status" class="mt-2 text-base text-n-slate-11">
      {{ $t('RESET_PASSWORD.SENT.IF_EXISTS') }}
      <b class="block font-semibold break-all text-n-slate-12">
        {{ credentials.email }}
      </b>
    </p>
    <p class="mt-2 text-base text-n-slate-11">
      {{ $t('RESET_PASSWORD.SENT.WHAT_TO_DO') }}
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
        :is-loading="resetPassword.showLoading"
        @click="submit"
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
      <button
        type="button"
        class="inline-flex items-center min-h-11 text-link"
        @click="isSent = false"
      >
        {{ $t('REGISTER.VERIFY_EMAIL.WRONG_EMAIL') }}
      </button>
      <router-link
        class="inline-flex items-center min-h-11 text-link"
        :to="{ name: 'login', state: { email: credentials.email } }"
      >
        {{ $t('LOGIN.SUBMIT') }}
      </router-link>
    </div>
  </AuthCard>
  <div
    v-else
    class="flex flex-col justify-center w-full min-h-screen px-4 py-12 bg-n-brand/5 dark:bg-n-background sm:px-6 lg:px-8"
  >
    <form
      class="bg-white shadow sm:mx-auto sm:w-full sm:max-w-lg dark:bg-n-solid-2 p-5 sm:p-11 sm:shadow-lg rounded-lg"
      @submit.prevent="submit"
    >
      <h1
        class="mb-1 text-2xl font-medium tracking-tight text-left text-n-slate-12"
      >
        {{ $t('RESET_PASSWORD.TITLE') }}
      </h1>
      <p
        class="mb-4 text-sm font-normal leading-6 tracking-normal text-n-slate-11"
      >
        {{ replaceInstallationName($t('RESET_PASSWORD.DESCRIPTION')) }}
      </p>
      <div class="space-y-5">
        <FormInput
          v-model="credentials.email"
          name="email_address"
          type="email"
          autocomplete="email"
          :label="$t('RESET_PASSWORD.EMAIL.LABEL')"
          :has-error="v$.credentials.email.$error"
          :error-message="$t('RESET_PASSWORD.EMAIL.ERROR')"
          :placeholder="$t('RESET_PASSWORD.EMAIL.PLACEHOLDER')"
          @input="v$.credentials.email.$touch"
        />
        <NextButton
          lg
          type="submit"
          data-testid="submit_button"
          class="w-full"
          :label="$t('RESET_PASSWORD.SUBMIT')"
          :disabled="v$.credentials.email.$invalid || resetPassword.showLoading"
          :is-loading="resetPassword.showLoading"
        />
      </div>
      <p class="mt-4 -mb-1 text-sm text-n-slate-11">
        {{ $t('RESET_PASSWORD.GO_BACK_TO_LOGIN') }}
        <router-link
          to="/app/login"
          class="inline-flex items-center min-h-11 px-1 text-link"
        >
          {{ $t('LOGIN.SUBMIT') }}
        </router-link>
      </p>
    </form>
  </div>
</template>
