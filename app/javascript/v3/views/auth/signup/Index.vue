<script setup>
import SignupForm from './components/Signup/Form.vue';
import AuthCard from '../../../components/AuthCard.vue';
</script>

<template>
  <AuthCard :title="$t('REGISTER.TRY_WOOT')">
    <p class="flex items-center mb-3 text-sm text-n-slate-11">
      {{ $t('REGISTER.HAVE_AN_ACCOUNT') }}
      <router-link
        class="inline-flex items-center min-h-11 px-2 text-link"
        to="/app/login"
      >
        {{ $t('LOGIN.SUBMIT') }}
      </router-link>
    </p>
    <SignupForm />
  </AuthCard>
</template>
