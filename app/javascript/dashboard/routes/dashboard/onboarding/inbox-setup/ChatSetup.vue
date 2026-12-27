<script setup>
import { computed, onMounted, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { until, useShare } from '@vueuse/core';
import { useStore } from 'dashboard/composables/store';
import Icon from 'dashboard/components-next/icon/Icon.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import Spinner from 'dashboard/components-next/spinner/Spinner.vue';
import CopyButton from './CopyButton.vue';
import FirstMessage from './FirstMessage.vue';
import jeliApi from '../shared/jeliApi';

const props = defineProps({
  inbox: { type: Object, default: null },
  businessName: { type: String, default: '' },
  isFinishing: { type: Boolean, default: false },
});

defineEmits(['reply']);

const { t } = useI18n();
const store = useStore();
const { share, isSupported: canShare } = useShare();

const createError = ref('');
const site = ref(null); // { seen, host }
const siteError = ref('');
const isChecking = ref(false);

const chatUrl = computed(
  () => `${window.location.origin}/chat/${props.inbox?.website_token}`
);

const create = async () => {
  createError.value = '';
  try {
    await store.dispatch('inboxes/createChannel', {
      name: props.businessName,
      channel: { type: 'web_widget' },
    });
  } catch ({ errorCode, message }) {
    createError.value = errorCode ? message : t('START.CONNECTION_ERROR');
  }
};
onMounted(async () => {
  // «Назад» и снова сюда: прошлый запрос ещё идёт, второй создал бы второй чат.
  await until(() => store.getters['inboxes/getUIFlags'].isCreating).toBe(false);
  if (!props.inbox) create();
});

const checkSite = async () => {
  isChecking.value = true;
  siteError.value = '';
  try {
    const { data } = await jeliApi.widgetStatus(props.inbox.id);
    site.value = data;
  } catch {
    siteError.value = t('START.CONNECTION_ERROR');
  } finally {
    isChecking.value = false;
  }
};
</script>

<template>
  <div v-if="inbox" class="mt-6">
    <h2 class="text-base font-semibold text-n-slate-12">
      {{ t('START.CHAT.LINK_TITLE') }}
    </h2>
    <p class="mt-1 text-sm text-n-slate-11">
      {{ t('START.CHAT.LINK_TEXT') }}
    </p>
    <p
      class="p-3 mt-3 text-sm break-all rounded-lg bg-n-solid-1 outline outline-1 outline-n-weak text-n-slate-12"
    >
      {{ chatUrl }}
    </p>
    <div class="flex flex-wrap gap-2 mt-2">
      <CopyButton class="flex-1" :value="chatUrl" />
      <NextButton
        v-if="canShare"
        type="button"
        slate
        faded
        class="flex-1 !h-11"
        icon="i-lucide-share-2"
        :label="t('START.CHAT.SHARE')"
        @click="share({ title: businessName, url: chatUrl }).catch(() => {})"
      />
    </div>
    <h2 class="mt-6 text-base font-semibold text-n-slate-12">
      {{ t('START.CHAT.TRY_TITLE') }}
    </h2>
    <p class="mt-1 text-sm text-n-slate-11">{{ t('START.CHAT.TRY_TEXT') }}</p>
    <a
      :href="chatUrl"
      target="_blank"
      rel="noopener noreferrer"
      class="flex items-center justify-center w-full h-12 mt-3 text-base font-medium text-white rounded-lg bg-n-brand hover:brightness-110"
    >
      {{ t('START.CHAT.OPEN') }}
    </a>
    <FirstMessage
      :inbox-id="inbox.id"
      :is-finishing="isFinishing"
      @reply="$emit('reply', $event)"
    />
    <details class="group mt-6">
      <summary
        class="flex items-center text-base font-medium cursor-pointer min-h-11 text-n-blue-11"
      >
        {{ t('START.CHAT.SITE_TITLE') }}
        <Icon
          icon="i-lucide-chevron-down"
          class="size-5 ms-1 group-open:rotate-180"
        />
      </summary>
      <p class="mt-1 text-sm text-n-slate-11">
        {{ t('START.CHAT.SITE_TEXT') }}
      </p>
      <pre
        dir="ltr"
        tabindex="0"
        :aria-label="t('START.CHAT.COPY_CODE')"
        class="p-3 mt-3 overflow-auto text-xs rounded-lg max-h-48 bg-n-slate-3 text-n-slate-12"
        >{{ inbox.web_widget_script }}</pre
      >
      <CopyButton
        class="w-full mt-2"
        :value="inbox.web_widget_script"
        :label="t('START.CHAT.COPY_CODE')"
      />
      <NextButton
        type="button"
        blue
        faded
        class="w-full mt-2 !h-11"
        :label="t('START.CHAT.CHECK_SITE')"
        :is-loading="isChecking"
        :disabled="isChecking"
        @click="checkSite"
      />
      <p
        role="status"
        class="mt-2 text-sm empty:hidden"
        :class="{
          'text-n-ruby-11': siteError,
          'text-n-teal-11': !siteError && site?.seen,
          'text-n-slate-11': !siteError && !site?.seen,
        }"
      >
        <template v-if="siteError">{{ siteError }}</template>
        <template v-else-if="site?.seen">
          {{ t('START.CHAT.SITE_SEEN', { host: site.host }) }}
        </template>
        <template v-else-if="site">{{ t('START.CHAT.SITE_UNSEEN') }}</template>
      </p>
    </details>
  </div>

  <div v-else-if="createError" class="mt-6">
    <p role="alert" class="text-base text-n-ruby-11">{{ createError }}</p>
    <NextButton
      lg
      type="button"
      class="w-full mt-4"
      :label="t('START.RETRY')"
      @click="create"
    />
  </div>

  <p
    v-else
    role="status"
    class="flex items-center gap-3 mt-6 text-base text-n-slate-11"
  >
    <Spinner :size="20" />
    {{ t('START.CHAT.CREATING') }}
  </p>
</template>
