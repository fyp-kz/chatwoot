<script setup>
import { useClipboard } from '@vueuse/core';
import { useI18n } from 'vue-i18n';
import NextButton from 'dashboard/components-next/button/Button.vue';

const props = defineProps({
  value: { type: String, required: true },
  label: { type: String, default: '' },
});

const { t } = useI18n();
// legacy: копирует и там, где браузер закрывает буфер обмена (http, старые телефоны)
const { copy, copied } = useClipboard({ legacy: true, copiedDuring: 2000 });
</script>

<template>
  <NextButton
    type="button"
    slate
    faded
    class="flex-shrink-0 !h-11"
    :icon="copied ? 'i-lucide-check' : 'i-lucide-copy'"
    :label="copied ? t('START.COPIED') : label || t('START.COPY')"
    @click="copy(props.value)"
  />
</template>
