<script setup>
import { computed, ref } from 'vue';
import { useI18n } from 'vue-i18n';
import { useStore } from 'dashboard/composables/store';
import Icon from 'dashboard/components-next/icon/Icon.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import ChatPreview from './ChatPreview.vue';
import CopyButton from './CopyButton.vue';
import FirstMessage from './FirstMessage.vue';
import { suggestBotUsername } from './botUsername';

const props = defineProps({
  inbox: { type: Object, default: null },
  businessName: { type: String, default: '' },
  accountId: { type: Number, required: true },
  isFinishing: { type: Boolean, default: false },
});

defineEmits(['reply']);

const BOTFATHER_URL = 'https://t.me/BotFather';
const NEW_BOT = '/newbot';

const { t } = useI18n();
const store = useStore();

const pasted = ref('');
const error = ref(null); // { code, message }
const isConnecting = ref(false);

const username = computed(() =>
  suggestBotUsername(props.businessName, props.accountId)
);
const botUrl = computed(() => `https://t.me/${props.inbox?.bot_name}`);
const needsBotFather = computed(() => error.value?.code?.startsWith('token_'));

// Ответы BotFather приходят по-английски, поэтому на рисунках они такие же.
const previews = computed(() => ({
  command: [
    { text: NEW_BOT, mine: true },
    { text: 'Alright, a new bot. How are we going to call it?' },
  ],
  name: [
    { text: props.businessName, mine: true },
    {
      text: "Good. Now let's choose a username for your bot. It must end in bot.",
    },
  ],
  done: [
    { text: username.value, mine: true },
    {
      text: `Done! Congratulations on your new bot.\n…\nUse this token to access the HTTP API:\n1234567890:AAExampleExample\n…`,
    },
  ],
}));

const connect = async () => {
  if (isConnecting.value) return;
  if (!pasted.value.trim()) {
    error.value = { message: t('START.TELEGRAM.PASTE_REQUIRED') };
    document.getElementById('bot-message').focus();
    return;
  }
  isConnecting.value = true;
  error.value = null;
  try {
    await store.dispatch('inboxes/createChannel', {
      channel: { type: 'telegram', bot_token: pasted.value },
    });
    pasted.value = '';
  } catch ({ errorCode, message }) {
    error.value = {
      code: errorCode,
      message: errorCode ? message : t('START.CONNECTION_ERROR'),
    };
    // Бот мог подключиться в другой вкладке: тогда экран сам покажет его.
    if (errorCode === 'token_taken') store.dispatch('inboxes/get');
  } finally {
    isConnecting.value = false;
  }
};
</script>

<template>
  <div v-if="inbox" class="mt-6">
    <p class="text-base text-n-slate-12">
      {{ t('START.TELEGRAM.CONNECTED', { name: inbox.bot_name }) }}
    </p>
    <a
      :href="botUrl"
      target="_blank"
      rel="noopener noreferrer"
      class="flex items-center justify-center w-full h-12 mt-4 text-base font-medium text-white rounded-lg bg-n-brand hover:brightness-110"
    >
      {{ t('START.TELEGRAM.WRITE_TO_BOT') }}
    </a>
    <FirstMessage
      :inbox-id="inbox.id"
      :is-finishing="isFinishing"
      @reply="$emit('reply', $event)"
    />
    <p class="mt-6 text-sm text-n-slate-11">
      {{ t('START.TELEGRAM.SHARE') }}
    </p>
    <div class="flex items-center gap-2 mt-2">
      <span class="flex-1 min-w-0 text-base truncate text-n-slate-12">
        {{ botUrl }}
      </span>
      <CopyButton :value="botUrl" />
    </div>
  </div>

  <div v-else class="mt-6">
    <ol class="space-y-6 [&>li]:list-none">
      <li>
        <h2 class="text-base font-semibold text-n-slate-12">
          {{ t('START.TELEGRAM.STEP_OPEN') }}
        </h2>
        <p class="mt-1 text-sm text-n-slate-11">
          {{ t('START.TELEGRAM.STEP_OPEN_TEXT') }}
        </p>
        <a
          :href="BOTFATHER_URL"
          target="_blank"
          rel="noopener noreferrer"
          class="flex items-center justify-center w-full h-12 mt-3 text-base font-medium text-white rounded-lg bg-n-brand hover:brightness-110"
        >
          {{ t('START.TELEGRAM.OPEN_BOTFATHER') }}
        </a>
      </li>
      <li>
        <h2 class="text-base font-semibold text-n-slate-12">
          {{ t('START.TELEGRAM.STEP_COMMAND') }}
        </h2>
        <div class="flex items-center gap-2 mt-2">
          <code class="flex-1 min-w-0 text-base truncate text-n-slate-12">
            {{ NEW_BOT }}
          </code>
          <CopyButton :value="NEW_BOT" />
        </div>
        <ChatPreview
          :label="t('START.TELEGRAM.PREVIEW')"
          :messages="previews.command"
        />
      </li>
      <li>
        <h2 class="text-base font-semibold text-n-slate-12">
          {{ t('START.TELEGRAM.STEP_NAME') }}
        </h2>
        <p class="mt-1 text-sm text-n-slate-11">
          {{ t('START.TELEGRAM.STEP_NAME_TEXT') }}
        </p>
        <div class="flex items-center gap-2 mt-2">
          <span class="flex-1 min-w-0 text-base truncate text-n-slate-12">
            {{ businessName }}
          </span>
          <CopyButton :value="businessName" />
        </div>
        <ChatPreview
          :label="t('START.TELEGRAM.PREVIEW')"
          :messages="previews.name"
        />
      </li>
      <li>
        <h2 class="text-base font-semibold text-n-slate-12">
          {{ t('START.TELEGRAM.STEP_USERNAME') }}
        </h2>
        <p class="mt-1 text-sm text-n-slate-11">
          {{ t('START.TELEGRAM.STEP_USERNAME_TEXT') }}
        </p>
        <div class="flex items-center gap-2 mt-2">
          <code class="flex-1 min-w-0 text-base break-all text-n-slate-12">
            {{ username }}
          </code>
          <CopyButton :value="username" />
        </div>
      </li>
      <li>
        <h2 class="text-base font-semibold text-n-slate-12">
          {{ t('START.TELEGRAM.STEP_COPY') }}
        </h2>
        <p class="mt-1 text-sm text-n-slate-11">
          {{ t('START.TELEGRAM.STEP_COPY_TEXT') }}
        </p>
        <ChatPreview
          :label="t('START.TELEGRAM.PREVIEW')"
          :messages="previews.done"
        />
      </li>
      <li>
        <form novalidate @submit.prevent="connect">
          <label
            for="bot-message"
            class="text-base font-semibold text-n-slate-12"
          >
            {{ t('START.TELEGRAM.STEP_PASTE') }}
          </label>
          <p id="bot-message-help" class="mt-1 text-sm text-n-slate-11">
            {{ t('START.TELEGRAM.TOKEN_NOTE') }}
          </p>
          <textarea
            id="bot-message"
            v-model="pasted"
            rows="4"
            autocomplete="off"
            autocapitalize="off"
            spellcheck="false"
            :placeholder="t('START.TELEGRAM.PASTE_PLACEHOLDER')"
            :aria-invalid="Boolean(error)"
            :aria-describedby="error ? 'bot-message-error' : 'bot-message-help'"
            class="block w-full p-3 mt-2 mb-0 text-base border-none rounded-lg reset-base outline outline-1 focus:outline-2 focus:outline-n-brand bg-n-solid-1 text-n-slate-12 placeholder:text-n-slate-10"
            :class="error ? 'outline-n-ruby-8' : 'outline-n-weak'"
          />
          <p
            v-if="error"
            id="bot-message-error"
            role="alert"
            class="mt-2 text-sm text-n-ruby-11"
          >
            {{ error.message }}
          </p>
          <a
            v-if="needsBotFather"
            :href="BOTFATHER_URL"
            target="_blank"
            rel="noopener noreferrer"
            class="inline-flex items-center text-sm font-medium min-h-11 text-n-blue-11 hover:underline"
          >
            {{ t('START.TELEGRAM.OPEN_BOTFATHER') }}
          </a>
          <NextButton
            lg
            type="submit"
            class="w-full mt-3"
            :label="
              isConnecting
                ? t('START.TELEGRAM.CONNECTING')
                : t('START.TELEGRAM.CONNECT')
            "
            :is-loading="isConnecting"
            :disabled="isConnecting"
          />
        </form>
      </li>
    </ol>
    <details class="group mt-6 text-sm text-n-slate-11">
      <summary
        class="flex items-center font-medium cursor-pointer min-h-11 text-n-blue-11"
      >
        {{ t('START.TELEGRAM.HAVE_BOT') }}
        <Icon
          icon="i-lucide-chevron-down"
          class="size-5 ms-1 group-open:rotate-180"
        />
      </summary>
      <p>{{ t('START.TELEGRAM.HAVE_BOT_TEXT') }}</p>
    </details>
  </div>
</template>
