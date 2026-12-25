import { flushPromises, mount } from '@vue/test-utils';
import { reactive, ref } from 'vue';
import InboxSetup from '../../InboxSetup.vue';

const { dispatch, push, finishOnboarding, state } = vi.hoisted(() => ({
  dispatch: vi.fn(),
  push: vi.fn(),
  finishOnboarding: vi.fn(),
  state: {},
}));

vi.mock('vue-i18n', () => ({ useI18n: () => ({ t: key => key }) }));
vi.mock('vue-router', () => ({
  useRoute: () => state.route,
  useRouter: () => ({ push }),
}));
vi.mock('dashboard/composables', () => ({ useAlert: vi.fn() }));
vi.mock('dashboard/composables/store', () => ({
  useStore: () => ({
    dispatch,
    getters: { 'inboxes/getUIFlags': { isCreating: false } },
  }),
  useMapGetter: () => ref([]),
}));
vi.mock('dashboard/composables/useAccount', () => ({
  useAccount: () => ({
    accountId: ref(1),
    currentAccount: state.account,
    finishOnboarding,
  }),
}));

const mountScreen = () =>
  mount(InboxSetup, {
    global: {
      stubs: {
        OnboardingLayout: { template: '<main><slot /></main>' },
        NextButton: {
          props: ['label'],
          template: '<button>{{ label }}</button>',
        },
        Input: true,
        Icon: true,
        Spinner: true,
      },
    },
  });

const created = () =>
  dispatch.mock.calls.filter(([name]) => name === 'inboxes/createChannel');

beforeEach(() => {
  vi.clearAllMocks();
  state.route = reactive({ query: {} });
  state.account = ref({});
  dispatch.mockResolvedValue(true);
});

describe('InboxSetup', () => {
  it('creates the chat only once the account name is known', async () => {
    let loadAccount;
    state.route.query = { channel: 'chat' };
    dispatch.mockImplementation(name =>
      name === 'accounts/get'
        ? new Promise(resolve => {
            loadAccount = resolve;
          })
        : Promise.resolve(true)
    );
    mountScreen();
    await flushPromises();
    expect(created()).toHaveLength(0);

    state.account.value = { name: 'Гүлзар' };
    loadAccount();
    await flushPromises();
    expect(created()).toEqual([
      [
        'inboxes/createChannel',
        { name: 'Гүлзар', channel: { type: 'web_widget' } },
      ],
    ]);
  });

  it('offers a retry instead of a nameless chat when the account fails to load', async () => {
    state.route.query = { channel: 'chat' };
    const wrapper = mountScreen();
    await flushPromises();
    expect(created()).toHaveLength(0);
    expect(wrapper.text()).toContain('START.RETRY');
  });

  it('remembers the WhatsApp request after a reload', async () => {
    state.account.value = {
      name: 'Гүлзар',
      custom_attributes: { whatsapp_request: { phone: '+77012345678' } },
    };
    const wrapper = mountScreen();
    await flushPromises();
    expect(wrapper.text()).toContain('START.CHANNELS.WHATSAPP_SENT');

    state.route.query = { channel: 'whatsapp' };
    await flushPromises();
    expect(wrapper.text()).toContain('START.WHATSAPP.SENT');
    expect(wrapper.text()).toContain('START.WHATSAPP.CHANGE');
  });

  it('closes onboarding before opening the full channel list', async () => {
    state.account.value = { name: 'Гүлзар' };
    const wrapper = mountScreen();
    await flushPromises();
    await wrapper
      .findAll('button')
      .find(button => button.text() === 'START.CHANNELS.OTHER')
      .trigger('click');
    await flushPromises();
    expect(finishOnboarding).toHaveBeenCalled();
    expect(push).toHaveBeenCalledWith({
      name: 'settings_inbox_new',
      params: { accountId: 1 },
    });
  });
});
