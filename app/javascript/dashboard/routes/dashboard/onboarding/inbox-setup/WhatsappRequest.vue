<script setup>
import { ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useStore } from 'dashboard/composables/store';
import Input from 'dashboard/components-next/input/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import jeliApi from '../shared/jeliApi';

const props = defineProps({
  requestedPhone: { type: String, default: '' },
});

const { t } = useI18n();
const store = useStore();

const phone = ref(props.requestedPhone);
const sentPhone = ref(props.requestedPhone);
const error = ref('');
const isSending = ref(false);

const send = async () => {
  if (isSending.value) return;
  error.value = '';
  if (!phone.value.trim()) {
    error.value = t('START.WHATSAPP.PHONE_REQUIRED');
    document.getElementById('whatsapp-phone').focus();
    return;
  }
  isSending.value = true;
  try {
    const { data } = await jeliApi.requestWhatsapp(phone.value);
    sentPhone.value = data.phone || phone.value;
    store.dispatch('accounts/get', { silent: true });
  } catch ({ response }) {
    error.value = response?.data?.message || t('START.CONNECTION_ERROR');
  } finally {
    isSending.value = false;
  }
};
</script>

<template>
  <div v-if="sentPhone" class="mt-6" role="status">
    <p class="text-base font-medium text-n-teal-11">
      {{ t('START.WHATSAPP.SENT', { phone: sentPhone }) }}
    </p>
    <h2 class="mt-6 text-base font-semibold text-n-slate-12">
      {{ t('START.WHATSAPP.NEXT_TITLE') }}
    </h2>
    <ol class="mt-2 space-y-2 text-base list-decimal ps-5 text-n-slate-11">
      <li>{{ t('START.WHATSAPP.NEXT_1') }}</li>
      <li>{{ t('START.WHATSAPP.NEXT_2') }}</li>
      <li>{{ t('START.WHATSAPP.NEXT_3') }}</li>
    </ol>
    <NextButton
      type="button"
      slate
      faded
      class="mt-4 !h-11"
      :label="t('START.WHATSAPP.CHANGE')"
      @click="sentPhone = ''"
    />
  </div>
  <form v-else class="mt-6" novalidate @submit.prevent="send">
    <Input
      id="whatsapp-phone"
      v-model="phone"
      type="tel"
      autocomplete="tel"
      :label="t('START.WHATSAPP.PHONE')"
      :placeholder="t('START.WHATSAPP.PHONE_PLACEHOLDER')"
      :message-type="error ? 'error' : 'info'"
      :aria-invalid="Boolean(error)"
      custom-input-class="!h-12 !text-base"
    />
    <p v-if="error" role="alert" class="mt-2 text-sm text-n-ruby-11">
      {{ error }}
    </p>
    <NextButton
      lg
      type="submit"
      class="w-full mt-4"
      :label="t('START.WHATSAPP.SEND')"
      :is-loading="isSending"
      :disabled="isSending"
    />
  </form>
</template>
