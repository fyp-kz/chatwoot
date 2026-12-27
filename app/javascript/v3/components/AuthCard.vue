<script setup>
import { computed } from 'vue';
import { useStore } from 'vuex';

defineProps({
  title: { type: String, required: true },
});

const store = useStore();
const globalConfig = computed(() => store.getters['globalConfig/get']);
</script>

<template>
  <main
    class="flex flex-col items-center w-full min-h-screen px-4 py-8 sm:py-16 bg-n-brand/5 dark:bg-n-background"
  >
    <img
      :src="globalConfig.logo"
      :alt="globalConfig.installationName"
      class="block w-auto h-8"
      :class="{ 'dark:hidden': globalConfig.logoDark }"
    />
    <img
      v-if="globalConfig.logoDark"
      :src="globalConfig.logoDark"
      :alt="globalConfig.installationName"
      class="hidden w-auto h-8 dark:block"
    />
    <section
      class="w-full max-w-md p-5 mt-6 rounded-lg shadow sm:p-10 bg-white dark:bg-n-solid-2"
    >
      <h1 class="text-2xl font-semibold text-n-slate-12">{{ title }}</h1>
      <slot />
    </section>
  </main>
</template>
