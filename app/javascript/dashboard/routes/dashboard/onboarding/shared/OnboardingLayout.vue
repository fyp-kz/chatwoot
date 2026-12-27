<script setup>
import { useMapGetter } from 'dashboard/composables/store';

defineProps({
  title: { type: String, required: true },
  subtitle: { type: String, default: '' },
});

const globalConfig = useMapGetter('globalConfig/get');
</script>

<template>
  <main
    class="flex-1 w-full h-full min-h-0 px-4 py-6 overflow-y-auto bg-n-surface-2 sm:py-12"
  >
    <div class="w-full max-w-lg pb-8 mx-auto">
      <img
        :src="globalConfig.logo"
        :alt="globalConfig.installationName"
        class="block w-auto h-7"
        :class="{ 'dark:hidden': globalConfig.logoDark }"
      />
      <img
        v-if="globalConfig.logoDark"
        :src="globalConfig.logoDark"
        :alt="globalConfig.installationName"
        class="hidden w-auto h-7 dark:block"
      />
      <slot name="top" />
      <h1 class="mt-6 text-2xl font-semibold text-n-slate-12">{{ title }}</h1>
      <p v-if="subtitle" class="mt-1 text-base text-n-slate-11">
        {{ subtitle }}
      </p>
      <slot />
    </div>
  </main>
</template>
