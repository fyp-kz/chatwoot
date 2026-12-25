<script setup>
import { computed, nextTick, onMounted, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useRoute, useRouter } from 'vue-router';
import { useStore, useMapGetter } from 'dashboard/composables/store';
import { useAlert } from 'dashboard/composables';
import { useAccount } from 'dashboard/composables/useAccount';
import { INBOX_TYPES } from 'dashboard/helper/inbox';
import Icon from 'dashboard/components-next/icon/Icon.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import Spinner from 'dashboard/components-next/spinner/Spinner.vue';
import OnboardingLayout from './shared/OnboardingLayout.vue';
import ChatSetup from './inbox-setup/ChatSetup.vue';
import TelegramSetup from './inbox-setup/TelegramSetup.vue';
import WhatsappRequest from './inbox-setup/WhatsappRequest.vue';

const { t } = useI18n();
const route = useRoute();
const router = useRouter();
const store = useStore();
const { accountId, currentAccount, finishOnboarding } = useAccount();

const inboxes = useMapGetter('inboxes/getInboxes');
const loadState = ref('loading'); // loading | ready | failed
const isFinishing = ref(false);

const businessName = computed(() => currentAccount.value?.name || '');
const whatsappPhone = computed(
  () => currentAccount.value?.custom_attributes?.whatsapp_request?.phone || ''
);
const findInbox = type =>
  inboxes.value.find(({ channel_type: channelType }) => channelType === type);
const telegramInbox = computed(() => findInbox(INBOX_TYPES.TELEGRAM));
const chatInbox = computed(() => findInbox(INBOX_TYPES.WEB));

const channels = computed(() => [
  {
    key: 'telegram',
    icon: 'i-woot-telegram',
    title: t('START.CHANNELS.TELEGRAM'),
    text: telegramInbox.value
      ? t('START.CHANNELS.CONNECTED')
      : t('START.CHANNELS.TELEGRAM_TEXT'),
    isConnected: Boolean(telegramInbox.value),
    heading: telegramInbox.value
      ? t('START.TELEGRAM.CONNECTED_TITLE')
      : t('START.TELEGRAM.TITLE'),
    subtitle: telegramInbox.value ? '' : t('START.TELEGRAM.SUBTITLE'),
  },
  {
    key: 'chat',
    icon: 'i-woot-website',
    title: t('START.CHANNELS.CHAT'),
    text: chatInbox.value
      ? t('START.CHANNELS.CONNECTED')
      : t('START.CHANNELS.CHAT_TEXT'),
    isConnected: Boolean(chatInbox.value),
    heading: t('START.CHAT.TITLE'),
    subtitle: '',
  },
  {
    key: 'whatsapp',
    icon: 'i-woot-whatsapp',
    title: t('START.CHANNELS.WHATSAPP'),
    text: whatsappPhone.value
      ? t('START.CHANNELS.WHATSAPP_SENT')
      : t('START.CHANNELS.WHATSAPP_TEXT'),
    isConnected: false,
    heading: t('START.WHATSAPP.TITLE'),
    subtitle: whatsappPhone.value ? '' : t('START.WHATSAPP.SUBTITLE'),
  },
]);

// Выбранный канал живёт в адресе: «Назад» на телефоне и возврат из Telegram не сбивают шаг.
const current = computed(() =>
  channels.value.find(({ key }) => key === route.query.channel)
);
const isConnected = computed(() =>
  Boolean(telegramInbox.value || chatInbox.value)
);

const load = async () => {
  loadState.value = 'loading';
  const [isLoaded] = await Promise.all([
    store.dispatch('inboxes/get'),
    // При открытии по прямому адресу кабинет ещё не загружен, а шагам нужно его название.
    businessName.value || store.dispatch('accounts/get', { silent: true }),
  ]);
  loadState.value = isLoaded && businessName.value ? 'ready' : 'failed';
};
onMounted(load);

watch(
  () => [route.query.channel, current.value?.isConnected],
  async () => {
    await nextTick();
    document.querySelector('main')?.scrollTo(0, 0);
  }
);

const open = channel => router.push({ query: channel ? { channel } : {} });

const finish = async (name, params) => {
  if (isFinishing.value) return;
  isFinishing.value = true;
  try {
    await finishOnboarding({ onboarding_step: 'inbox_setup' });
    // Охранник маршрутов смотрит на шаг в профиле, поэтому обновляем его до перехода.
    await store.dispatch('setUser');
    router.push({ name, params: { accountId: accountId.value, ...params } });
  } catch {
    useAlert(t('START.CONNECTION_ERROR'));
  } finally {
    isFinishing.value = false;
  }
};
</script>

<template>
  <OnboardingLayout
    :title="current ? current.heading : t('START.CHANNELS.TITLE')"
    :subtitle="current ? current.subtitle : t('START.CHANNELS.SUBTITLE')"
  >
    <template v-if="current" #top>
      <NextButton
        type="button"
        slate
        ghost
        class="mt-4 -mb-4 -ms-3 !h-11"
        icon="i-lucide-arrow-left"
        :label="t('START.BACK')"
        @click="open('')"
      />
    </template>

    <p
      v-if="loadState === 'loading'"
      role="status"
      class="flex items-center gap-3 mt-6 text-base text-n-slate-11"
    >
      <Spinner :size="20" />
      {{ t('START.LOADING') }}
    </p>
    <div v-else-if="loadState === 'failed'" class="mt-6">
      <p role="alert" class="text-base text-n-ruby-11">
        {{ t('START.CONNECTION_ERROR') }}
      </p>
      <NextButton
        lg
        type="button"
        class="w-full mt-4"
        :label="t('START.RETRY')"
        @click="load"
      />
    </div>

    <TelegramSetup
      v-else-if="current?.key === 'telegram'"
      :inbox="telegramInbox"
      :business-name="businessName"
      :account-id="accountId"
      :is-finishing="isFinishing"
      @reply="finish('inbox_conversation', { conversation_id: $event })"
    />
    <ChatSetup
      v-else-if="current?.key === 'chat'"
      :inbox="chatInbox"
      :business-name="businessName"
      :is-finishing="isFinishing"
      @reply="finish('inbox_conversation', { conversation_id: $event })"
    />
    <WhatsappRequest
      v-else-if="current?.key === 'whatsapp'"
      :requested-phone="whatsappPhone"
    />

    <div v-else class="mt-6 space-y-3">
      <button
        v-for="channel in channels"
        :key="channel.key"
        type="button"
        class="flex items-center w-full gap-3 p-4 transition-colors border-0 text-start min-h-20 rounded-xl outline outline-1 bg-n-solid-1 outline-n-weak hover:outline-n-slate-6 focus-visible:outline-2 focus-visible:outline-n-brand"
        @click="open(channel.key)"
      >
        <Icon
          :icon="channel.icon"
          class="flex-shrink-0 size-7 text-n-slate-11"
        />
        <span class="flex-1 min-w-0">
          <span class="block text-base font-medium text-n-slate-12">
            {{ channel.title }}
          </span>
          <span
            class="block text-sm"
            :class="channel.isConnected ? 'text-n-teal-11' : 'text-n-slate-11'"
          >
            {{ channel.text }}
          </span>
        </span>
        <Icon
          :icon="
            channel.isConnected
              ? 'i-lucide-circle-check-big'
              : 'i-lucide-chevron-right'
          "
          class="flex-shrink-0 size-5"
          :class="channel.isConnected ? 'text-n-teal-11' : 'text-n-slate-10'"
        />
      </button>
      <p class="px-4 text-sm text-n-slate-11">
        {{ t('START.CHANNELS.INSTAGRAM') }}
      </p>
      <NextButton
        type="button"
        slate
        ghost
        class="!h-11"
        :label="t('START.CHANNELS.OTHER')"
        :disabled="isFinishing"
        @click="finish('settings_inbox_new')"
      />
    </div>

    <NextButton
      lg
      type="button"
      slate
      :faded="isConnected"
      :ghost="!isConnected"
      class="w-full mt-8"
      :label="isConnected ? t('START.TO_DASHBOARD') : t('START.LATER')"
      :disabled="isFinishing"
      @click="finish('home')"
    />
  </OnboardingLayout>
</template>
