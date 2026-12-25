<script setup>
import { computed, ref, watch } from 'vue';
import { useDocumentVisibility, useTimeoutPoll } from '@vueuse/core';
import { useI18n } from 'vue-i18n';
import ConversationApi from 'dashboard/api/inbox/conversation';
import MessageApi from 'dashboard/api/inbox/message';
import Icon from 'dashboard/components-next/icon/Icon.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import Spinner from 'dashboard/components-next/spinner/Spinner.vue';
import { MESSAGE_TYPE } from 'shared/constants/messages';

const props = defineProps({
  inboxId: { type: Number, required: true },
  isFinishing: { type: Boolean, default: false },
});

defineEmits(['reply']);

const { t } = useI18n();
const visibility = useDocumentVisibility();
const conversation = ref(null);
const message = ref(null);
const isOffline = ref(false);

// «Старт» в Telegram тоже приходит сообщением: показываем его и ждём настоящее.
const isStart = computed(() => message.value?.content === '/start');
const isDone = computed(() => message.value && !isStart.value);

const text = computed(() => {
  if (isStart.value) return t('START.WAITING.PRESSED_START');
  return message.value?.content || t('START.WAITING.ATTACHMENT');
});

const check = async () => {
  try {
    const {
      data: {
        data: { payload: conversations },
      },
    } = await ConversationApi.get({
      inboxId: props.inboxId,
      status: 'all',
      assigneeType: 'all',
      page: 1,
    });
    isOffline.value = false;
    if (!conversations.length) return;
    // Последним может быть автоответ, поэтому ищем слова клиента в самом диалоге.
    const { data } = await MessageApi.getPreviousMessages({
      conversationId: conversations[0].id,
    });
    const incoming = data.payload.filter(
      ({ message_type: type }) => type === MESSAGE_TYPE.INCOMING
    );
    if (!incoming.length) return;
    [conversation.value] = conversations;
    message.value = incoming[incoming.length - 1];
  } catch {
    isOffline.value = true;
  }
};

const { pause, resume } = useTimeoutPoll(check, 3000, { immediate: false });
watch(
  [visibility, isDone],
  () => (visibility.value === 'visible' && !isDone.value ? resume() : pause()),
  { immediate: true }
);
</script>

<template>
  <div
    class="p-4 mt-4 rounded-xl outline outline-1 bg-n-solid-1"
    :class="message ? 'outline-n-teal-9' : 'outline-n-weak'"
    aria-live="polite"
  >
    <template v-if="message">
      <p class="flex items-center gap-2 text-sm font-medium text-n-teal-11">
        <Icon icon="i-lucide-circle-check-big" class="size-5" />
        {{ t('START.WAITING.ARRIVED') }}
      </p>
      <p class="mt-3 text-sm text-n-slate-11">
        {{ conversation.meta.sender.name }}
      </p>
      <p
        class="px-3 py-2 mt-1 text-base break-words rounded-xl rounded-bl-sm w-fit max-w-full bg-n-slate-3 text-n-slate-12 line-clamp-4"
      >
        {{ text }}
      </p>
      <NextButton
        lg
        type="button"
        class="w-full mt-4"
        :label="t('START.WAITING.REPLY')"
        :is-loading="isFinishing"
        :disabled="isFinishing"
        @click="$emit('reply', conversation.id)"
      />
    </template>
    <div v-else class="flex items-start gap-3">
      <Spinner :size="20" class="flex-shrink-0 mt-0.5 text-n-blue-11" />
      <div>
        <p class="text-base font-medium text-n-slate-12">
          {{ t('START.WAITING.TITLE') }}
        </p>
        <p class="mt-0.5 text-sm text-n-slate-11">
          {{
            isOffline
              ? t('START.WAITING.OFFLINE')
              : t('START.WAITING.DESCRIPTION')
          }}
        </p>
      </div>
    </div>
  </div>
</template>
