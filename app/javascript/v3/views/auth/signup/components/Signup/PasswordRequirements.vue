<script setup>
import { computed } from 'vue';
import { useI18n } from 'vue-i18n';
import Icon from 'dashboard/components-next/icon/Icon.vue';

const props = defineProps({
  password: { type: String, default: '' },
  showMissing: { type: Boolean, default: false },
});
const MIN_PASSWORD_LENGTH = 6;
const SPECIAL_CHAR_REGEX = /[!@#$%^&*()_+\-=[\]{}|'"/\\.,`<>:;?~]/;

const { t } = useI18n();

const requirements = computed(() => {
  const password = props.password || '';
  return [
    {
      id: 'length',
      met: password.length >= MIN_PASSWORD_LENGTH,
      label: t('REGISTER.PASSWORD.REQUIREMENTS_LENGTH', {
        min: MIN_PASSWORD_LENGTH,
      }),
    },
    {
      id: 'uppercase',
      met: /[A-Z]/.test(password),
      label: t('REGISTER.PASSWORD.REQUIREMENTS_UPPERCASE'),
    },
    {
      id: 'lowercase',
      met: /[a-z]/.test(password),
      label: t('REGISTER.PASSWORD.REQUIREMENTS_LOWERCASE'),
    },
    {
      id: 'number',
      met: /[0-9]/.test(password),
      label: t('REGISTER.PASSWORD.REQUIREMENTS_NUMBER'),
    },
    {
      id: 'special',
      met: SPECIAL_CHAR_REGEX.test(password),
      label: t('REGISTER.PASSWORD.REQUIREMENTS_SPECIAL'),
    },
  ];
});
</script>

<template>
  <ul id="password-rules" role="list" class="space-y-1 text-sm">
    <li
      v-for="item in requirements"
      :key="item.id"
      class="flex items-start gap-2"
      :class="{
        'text-n-teal-11': item.met,
        'text-n-slate-11': !item.met && !showMissing,
        'text-n-ruby-11': !item.met && showMissing,
      }"
    >
      <Icon
        class="flex-shrink-0 size-4 mt-0.5"
        :icon="item.met ? 'i-lucide-circle-check-big' : 'i-lucide-circle'"
      />
      {{ item.label }}
      <span class="sr-only">
        {{ item.met ? $t('REGISTER.PASSWORD.MET') : '' }}
      </span>
    </li>
  </ul>
</template>
