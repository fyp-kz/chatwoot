<script setup>
import { computed } from 'vue';
import { useI18n } from 'vue-i18n';
import { useRouter } from 'vue-router';
import { useMapGetter } from 'dashboard/composables/store';
import { useAccount } from 'dashboard/composables/useAccount';
import NextButton from 'dashboard/components-next/button/Button.vue';

const { t } = useI18n();
const router = useRouter();
const { accountScopedRoute } = useAccount();
const inboxes = useMapGetter('inboxes/getInboxes');

const hasChannel = computed(() => inboxes.value.length > 0);
</script>

<template>
  <div
    class="flex flex-col items-center max-w-sm gap-4 p-6 mx-auto text-center"
  >
    <p class="text-base text-n-slate-12">
      {{
        hasChannel ? t('START.EMPTY.HAS_CHANNEL') : t('START.EMPTY.NO_CHANNEL')
      }}
    </p>
    <NextButton
      type="button"
      class="!h-11"
      :slate="hasChannel"
      :faded="hasChannel"
      :label="hasChannel ? t('START.EMPTY.MANAGE') : t('START.EMPTY.CONNECT')"
      @click="router.push(accountScopedRoute('onboarding_inbox_setup'))"
    />
  </div>
</template>
