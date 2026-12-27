import { computed, ref } from 'vue';
import { useWindowSize } from '@vueuse/core';
import { useMapGetter } from 'dashboard/composables/store';
import { useUISettings } from 'dashboard/composables/useUISettings';
import wootConstants from 'dashboard/constants/globals';

// On small screens the contact sidebar covers the whole conversation, so it is
// opened for one conversation only and never read from or saved to the profile.
const openedForConversationId = ref(null);

export function useContactSidebar() {
  const { uiSettings, updateUISettings } = useUISettings();
  const { width } = useWindowSize();
  const currentChat = useMapGetter('getSelectedChat');

  const isSmallScreen = computed(
    () => width.value < wootConstants.SMALL_SCREEN_BREAKPOINT
  );

  const isContactSidebarOpen = computed(() => {
    const conversationId = currentChat.value?.id;
    if (!conversationId) return false;
    const {
      is_contact_sidebar_open: isSavedOpen,
      is_copilot_panel_open: isCopilotOpen,
    } = uiSettings.value;
    // The copilot panel takes the same place on small screens
    return isSmallScreen.value
      ? openedForConversationId.value === conversationId && !isCopilotOpen
      : !!isSavedOpen;
  });

  const setContactSidebarOpen = isOpen => {
    if (isSmallScreen.value) {
      openedForConversationId.value = isOpen ? currentChat.value?.id : null;
      if (uiSettings.value.is_copilot_panel_open) {
        updateUISettings({ is_copilot_panel_open: false });
      }
      return;
    }
    updateUISettings({
      is_contact_sidebar_open: isOpen,
      is_copilot_panel_open: false,
    });
  };

  const forgetSmallScreenSidebar = () => {
    openedForConversationId.value = null;
  };

  return {
    isSmallScreen,
    isContactSidebarOpen,
    setContactSidebarOpen,
    forgetSmallScreenSidebar,
  };
}
