<script setup>
import { computed, ref, watch } from 'vue';
import { useI18n } from 'vue-i18n';
import { useRouter } from 'vue-router';
import { useAccount } from 'dashboard/composables/useAccount';
import Icon from 'dashboard/components-next/icon/Icon.vue';
import Input from 'dashboard/components-next/input/Input.vue';
import NextButton from 'dashboard/components-next/button/Button.vue';
import OnboardingLayout from './shared/OnboardingLayout.vue';

// Так сервер называет кабинет, когда названия ещё нет (jeli.signup.account_name).
const UNNAMED = 'Мой кабинет';

const { t } = useI18n();
const router = useRouter();
const { accountId, currentAccount, finishOnboarding } = useAccount();

const name = ref('');
const businessType = ref('');
const isSubmitting = ref(false);
const showErrors = ref(false);
const serverError = ref('');

const types = computed(() => [
  { key: 'shop', icon: 'i-lucide-shopping-bag', label: t('START.TYPES.SHOP') },
  { key: 'beauty', icon: 'i-lucide-scissors', label: t('START.TYPES.BEAUTY') },
  { key: 'delivery', icon: 'i-lucide-truck', label: t('START.TYPES.DELIVERY') },
  {
    key: 'school',
    icon: 'i-lucide-graduation-cap',
    label: t('START.TYPES.SCHOOL'),
  },
  { key: 'other', icon: 'i-lucide-store', label: t('START.TYPES.OTHER') },
]);

watch(
  () => currentAccount.value?.name,
  value => {
    if (value && value !== UNNAMED && !name.value) name.value = value;
  },
  { immediate: true }
);

const nameError = computed(() =>
  showErrors.value && !name.value.trim() ? t('START.NAME_REQUIRED') : ''
);
const typeError = computed(() =>
  showErrors.value && !businessType.value ? t('START.TYPE_REQUIRED') : ''
);

const submit = async () => {
  if (isSubmitting.value) return;
  showErrors.value = true;
  serverError.value = '';
  if (nameError.value) document.getElementById('business-name').focus();
  if (nameError.value || typeError.value) return;

  isSubmitting.value = true;
  try {
    await finishOnboarding({
      onboarding_step: 'account_details',
      name: name.value.trim(),
      business_type: businessType.value,
    });
    router.push({
      name: 'onboarding_inbox_setup',
      params: { accountId: accountId.value },
    });
  } catch (error) {
    serverError.value =
      error?.response?.data?.message || t('START.CONNECTION_ERROR');
  } finally {
    isSubmitting.value = false;
  }
};
</script>

<template>
  <OnboardingLayout :title="t('START.TITLE')" :subtitle="t('START.SUBTITLE')">
    <form class="mt-6" novalidate @submit.prevent="submit">
      <Input
        id="business-name"
        v-model="name"
        :label="t('START.NAME')"
        :placeholder="t('START.NAME_PLACEHOLDER')"
        :message-type="nameError ? 'error' : 'info'"
        :aria-invalid="Boolean(nameError)"
        autocomplete="organization"
        maxlength="100"
        custom-input-class="!h-12 !text-base"
      />
      <p v-if="nameError" role="alert" class="mt-2 text-sm text-n-ruby-11">
        {{ nameError }}
      </p>
      <fieldset class="mt-6">
        <legend class="mb-2 text-heading-3 text-n-slate-12">
          {{ t('START.TYPE') }}
        </legend>
        <div class="space-y-2">
          <label
            v-for="type in types"
            :key="type.key"
            class="flex items-center gap-3 px-4 transition-colors cursor-pointer min-h-14 rounded-xl outline outline-1 has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-n-brand"
            :class="
              businessType === type.key
                ? 'outline-n-brand bg-n-brand/10'
                : 'outline-n-weak bg-n-solid-1 hover:outline-n-slate-6'
            "
          >
            <input
              v-model="businessType"
              type="radio"
              name="business_type"
              class="sr-only"
              :value="type.key"
            />
            <Icon :icon="type.icon" class="size-5 text-n-slate-11" />
            <span class="flex-1 text-base font-medium text-n-slate-12">
              {{ type.label }}
            </span>
            <Icon
              v-if="businessType === type.key"
              icon="i-lucide-check"
              class="size-5 text-n-blue-11"
            />
          </label>
        </div>
      </fieldset>
      <p
        v-if="typeError || serverError"
        role="alert"
        class="mt-3 text-sm text-n-ruby-11"
      >
        {{ typeError || serverError }}
      </p>
      <NextButton
        lg
        type="submit"
        class="w-full mt-6"
        :label="t('START.CONTINUE')"
        :is-loading="isSubmitting"
        :disabled="isSubmitting"
      />
    </form>
  </OnboardingLayout>
</template>
