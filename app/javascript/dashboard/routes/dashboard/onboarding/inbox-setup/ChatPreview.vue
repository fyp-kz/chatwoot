<script setup>
// Рисунок переписки: что человек увидит в Telegram.
defineProps({
  label: { type: String, required: true },
  messages: { type: Array, required: true }, // [{ text, mine }]
});
</script>

<template>
  <div
    role="img"
    :aria-label="label"
    class="flex flex-col gap-1.5 p-3 mt-3 text-sm rounded-xl bg-n-slate-3"
  >
    <div
      v-for="message in messages"
      :key="message.text"
      class="max-w-[85%] px-3 py-2 whitespace-pre-line break-words"
      :class="
        message.mine
          ? 'self-end rounded-xl rounded-br-sm bg-n-brand text-white'
          : 'self-start rounded-xl rounded-bl-sm bg-n-solid-1 text-n-slate-12'
      "
    >
      {{ message.text }}
    </div>
  </div>
</template>
