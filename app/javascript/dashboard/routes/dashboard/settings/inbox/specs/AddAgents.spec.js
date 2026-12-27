import { flushPromises, mount } from '@vue/test-utils';
import AddAgents from '../AddAgents.vue';
import InboxMembersAPI from 'dashboard/api/inboxMembers';
import router from 'dashboard/routes/index';

vi.mock('dashboard/routes/index', () => ({ default: { replace: vi.fn() } }));
vi.mock('dashboard/api/inboxMembers', () => ({ default: { update: vi.fn() } }));
vi.mock('dashboard/composables', () => ({ useAlert: vi.fn() }));
vi.mock('vuex', async importOriginal => ({
  ...(await importOriginal()),
  mapGetters: () => ({
    agentList() {
      return this.$store.agents;
    },
  }),
}));

const mountWith = async agents => {
  const wrapper = mount(AddAgents, {
    global: {
      mocks: {
        $t: key => key,
        $route: { params: { inbox_id: 7 } },
        $store: { agents, dispatch: vi.fn() },
      },
      stubs: { PageHeader: true, NextButton: true },
    },
  });
  await flushPromises();
  return wrapper;
};

beforeEach(() => vi.clearAllMocks());

describe('AddAgents', () => {
  it('adds the only person and goes straight on', async () => {
    await mountWith([{ id: 1, name: 'Айгерим' }]);
    expect(InboxMembersAPI.update).toHaveBeenCalledWith({
      inboxId: 7,
      agentList: [1],
    });
    expect(router.replace).toHaveBeenCalledWith(
      expect.objectContaining({ name: 'settings_inbox_finish' })
    );
  });

  it('waits for a choice in a team and keeps the list closed', async () => {
    const wrapper = await mountWith([
      { id: 1, name: 'Айгерим' },
      { id: 2, name: 'Данияр' },
    ]);
    expect(InboxMembersAPI.update).not.toHaveBeenCalled();
    expect(wrapper.findComponent({ name: 'DropdownMenu' }).exists()).toBe(
      false
    );
    expect(wrapper.text()).toContain('Данияр');
  });
});
