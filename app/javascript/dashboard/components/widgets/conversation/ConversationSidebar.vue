<script setup>
import { computed, onUnmounted } from 'vue';
import ContactPanel from 'dashboard/routes/dashboard/conversation/ContactPanel.vue';
import { useContactSidebar } from 'dashboard/composables/useContactSidebar';
import { vOnClickOutside } from '@vueuse/components';

defineProps({
  currentChat: {
    required: true,
    type: Object,
  },
});

const {
  isSmallScreen,
  isContactSidebarOpen,
  setContactSidebarOpen,
  forgetSmallScreenSidebar,
} = useContactSidebar();

const activeTab = computed(() => (isContactSidebarOpen.value ? 0 : null));

const closeContactPanel = () => {
  if (isSmallScreen.value && isContactSidebarOpen.value) {
    setContactSidebarOpen(false);
  }
};

// Leaving the conversation closes it, so coming back starts with the messages
onUnmounted(forgetSmallScreenSidebar);
</script>

<template>
  <div
    v-on-click-outside="[
      () => closeContactPanel(),
      {
        ignore: [
          'dialog.ProseMirror-prompt-backdrop',
          '[data-popover-content]',
          '[data-popover-backdrop]',
        ],
      },
    ]"
    class="bg-n-surface-2 h-full overflow-hidden flex flex-col fixed top-0 z-40 w-full max-w-sm transition-transform duration-300 ease-in-out ltr:right-0 rtl:left-0 md:static md:w-[320px] md:min-w-[320px] ltr:border-l rtl:border-r border-n-weak 2xl:min-w-[360px] 2xl:w-[360px] shadow-lg md:shadow-none"
    :class="[
      {
        'md:flex': activeTab === 0,
        'md:hidden': activeTab !== 0,
      },
    ]"
  >
    <div class="flex flex-1 overflow-auto">
      <ContactPanel
        v-show="activeTab === 0"
        :conversation-id="currentChat.id"
        :inbox-id="currentChat.inbox_id"
      />
    </div>
  </div>
</template>
