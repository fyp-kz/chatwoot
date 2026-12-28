import axios from 'axios';
import { reactive } from 'vue';
import conversationModule, { mutations } from '../../conversations';
import actions, {
  hasMessageFailedWithExternalError,
} from '../../conversations/actions';
import types from '../../../mutation-types';
const dataToSend = {
  payload: [
    {
      attribute_key: 'status',
      filter_operator: 'equal_to',
      values: ['open'],
      query_operator: null,
    },
  ],
};
import { dataReceived } from './testConversationResponse';

const commit = vi.fn();
const dispatch = vi.fn();
global.axios = axios;
vi.mock('axios');

describe('#hasMessageFailedWithExternalError', () => {
  it('returns false if message is sent', () => {
    const pendingMessage = {
      status: 'sent',
      content_attributes: {},
    };
    expect(hasMessageFailedWithExternalError(pendingMessage)).toBe(false);
  });
  it('returns false if status is not failed', () => {
    const pendingMessage = {
      status: 'progress',
      content_attributes: {},
    };
    expect(hasMessageFailedWithExternalError(pendingMessage)).toBe(false);
  });

  it('returns false if status is failed but no external error', () => {
    const pendingMessage = {
      status: 'failed',
      content_attributes: {},
    };
    expect(hasMessageFailedWithExternalError(pendingMessage)).toBe(false);
  });

  it('returns true if status is failed and has external error', () => {
    const pendingMessage = {
      status: 'failed',
      content_attributes: {
        external_error: 'error',
      },
    };
    expect(hasMessageFailedWithExternalError(pendingMessage)).toBe(true);
  });
});

describe('#sendMessageWithData', () => {
  const retry = { id: 7, conversation_id: 1, status: 'failed' };
  const local = { id: 'temp', echo_id: 'temp', conversation_id: 1 };
  let state;
  let context;

  beforeEach(() => {
    state = { allConversations: [{ id: 1, messages: [] }], attachments: {} };
    context = {
      state,
      commit: (type, payload) => mutations[type](state, payload),
    };
  });

  it.each(['sent', 'delivered', 'read'])(
    'keeps socket status %s when the retry response is lost',
    async status => {
      axios.post.mockRejectedValueOnce(new Error('offline'));
      const request = actions.sendMessageWithData(context, retry);
      const saved = { ...retry, status };
      context.commit(types.ADD_MESSAGE, saved);
      await request;
      expect(state.allConversations[0].messages).toEqual([saved]);
    }
  );

  it('keeps a socket failure and stores attachments from the response', async () => {
    const attachments = [{ id: 3 }];
    const saved = {
      id: 7,
      conversation_id: 1,
      content_attributes: { client_echo_id: local.id },
    };
    axios.mockResolvedValueOnce({ data: { ...saved, attachments } });
    const request = actions.sendMessageWithData(context, local);
    const failed = {
      ...saved,
      status: 'failed',
      content_attributes: {
        ...saved.content_attributes,
        external_error: 'blocked',
      },
    };
    context.commit(types.ADD_MESSAGE, failed);
    await request;
    expect(state.allConversations[0].messages).toEqual([failed]);
    expect(state.attachments[1]).toEqual(attachments);
  });

  it('accepts retry success after a stale background list refresh', async () => {
    const sent = { ...retry, status: 'sent' };
    axios.post.mockResolvedValueOnce({ data: sent });
    const request = actions.sendMessageWithData(context, retry);
    context.commit(types.SET_ALL_CONVERSATION, [{ id: 1, messages: [retry] }]);
    await request;
    expect(state.allConversations[0].messages).toEqual([sent]);
  });

  it('keeps a socket rejection during a saved retry', async () => {
    axios.post.mockResolvedValueOnce({ data: { ...retry, status: 'sent' } });
    const request = actions.sendMessageWithData(context, retry);
    const failed = {
      ...retry,
      content_attributes: { external_error: 'blocked' },
    };
    context.commit(types.ADD_MESSAGE, failed);
    await request;
    expect(state.allConversations[0].messages).toEqual([failed]);
  });

  it('shows a send failure after the store is cleared and reloaded', async () => {
    axios.mockRejectedValueOnce(new Error('offline'));
    const request = actions.sendMessageWithData(context, local);
    context.commit(types.EMPTY_ALL_CONVERSATION);
    context.commit(types.SET_ALL_CONVERSATION, [{ id: 1, messages: [] }]);
    await request;
    expect(state.allConversations[0].messages).toMatchObject([
      { ...local, status: 'failed' },
    ]);
  });

  it('shows a real retry failure', async () => {
    axios.post.mockRejectedValueOnce({
      response: { data: { error: 'offline' } },
    });
    const request = actions.sendMessageWithData(context, retry);
    expect(state.allConversations[0].messages[0].status).toBe('progress');
    await request;
    expect(state.allConversations[0].messages).toEqual([
      { ...retry, meta: { error: 'offline' } },
    ]);
  });

  it('marks a normal send as sent', async () => {
    const saved = { ...local, id: 7 };
    axios.mockResolvedValueOnce({ data: saved });
    await actions.sendMessageWithData(context, local);
    expect(state.allConversations[0].messages).toEqual([
      { ...saved, status: 'sent' },
    ]);
  });
});

describe('#actions', () => {
  describe('#getConversation', () => {
    it('sends correct actions if API is success', async () => {
      axios.get.mockResolvedValue({
        data: { id: 1, meta: { sender: { id: 1, name: 'Contact 1' } } },
      });
      await actions.getConversation({ commit }, 1);
      expect(commit.mock.calls).toEqual([
        [
          types.UPDATE_CONVERSATION,
          { id: 1, meta: { sender: { id: 1, name: 'Contact 1' } } },
        ],
        ['contacts/SET_CONTACT_ITEM', { id: 1, name: 'Contact 1' }],
      ]);
    });
    it('sends correct actions if API is error', async () => {
      axios.get.mockRejectedValue({ message: 'Incorrect header' });
      await actions.getConversation({ commit });
      expect(commit.mock.calls).toEqual([]);
    });
  });
  describe('#muteConversation', () => {
    it('sends correct actions if API is success', async () => {
      axios.get.mockResolvedValue(null);
      await actions.muteConversation({ commit }, 1);
      expect(commit.mock.calls).toEqual([[types.MUTE_CONVERSATION]]);
    });
    it('sends correct actions if API is error', async () => {
      axios.get.mockRejectedValue({ message: 'Incorrect header' });
      await actions.getConversation({ commit });
      expect(commit.mock.calls).toEqual([]);
    });
  });

  describe('#updateConversation', () => {
    it('sends setContact action and update_conversation mutation', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        labels: ['support'],
      };
      actions.updateConversation(
        { commit, rootState: { route: { name: 'home' } }, dispatch },
        conversation
      );
      expect(commit.mock.calls).toEqual([
        [types.UPDATE_CONVERSATION, conversation],
      ]);
      expect(dispatch.mock.calls).toEqual([
        [
          'conversationLabels/setConversationLabel',
          { id: 1, data: ['support'] },
        ],
        [
          'contacts/setContact',
          {
            id: 1,
            name: 'john-doe',
          },
        ],
      ]);
    });
  });

  describe('#addConversation', () => {
    it('doesnot send mutation if conversation is from a different inbox', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 2,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'home' } },
          dispatch,
          state: { currentInbox: 1, appliedFilters: [] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([]);
      expect(dispatch.mock.calls).toEqual([]);
    });

    it('doesnot send mutation if conversation filters are applied', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'home' } },
          dispatch,
          state: { currentInbox: 1, appliedFilters: [{ id: 'random-filter' }] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([]);
      expect(dispatch.mock.calls).toEqual([]);
    });

    it('doesnot send mutation if the view is conversation mentions', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'conversation_mentions' } },
          dispatch,
          state: { currentInbox: 1, appliedFilters: [{ id: 'random-filter' }] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([]);
      expect(dispatch.mock.calls).toEqual([]);
    });

    it('doesnot send mutation if the view is conversation folders', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'folder_conversations' } },
          dispatch,
          state: { currentInbox: 1, appliedFilters: [{ id: 'random-filter' }] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([]);
      expect(dispatch.mock.calls).toEqual([]);
    });

    it('sends correct mutations', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'home' } },
          dispatch,
          state: { currentInbox: 1, appliedFilters: [] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([
        [types.ADD_CONVERSATION, conversation],
      ]);
      expect(dispatch.mock.calls).toEqual([
        [
          'contacts/setContact',
          {
            id: 1,
            name: 'john-doe',
          },
        ],
      ]);
    });

    it('sends correct mutations if inbox filter is not available', () => {
      const conversation = {
        id: 1,
        messages: [],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      };
      actions.addConversation(
        {
          commit,
          rootState: { route: { name: 'home' } },
          dispatch,
          state: { appliedFilters: [] },
        },
        conversation
      );
      expect(commit.mock.calls).toEqual([
        [types.ADD_CONVERSATION, conversation],
      ]);
      expect(dispatch.mock.calls).toEqual([
        [
          'contacts/setContact',
          {
            id: 1,
            name: 'john-doe',
          },
        ],
      ]);
    });
  });

  describe('#addMessage', () => {
    it('sends correct mutations if message is incoming', () => {
      const message = {
        id: 1,
        message_type: 0,
        conversation_id: 1,
      };
      actions.addMessage({ commit }, message);
      expect(commit.mock.calls).toEqual([
        [types.ADD_MESSAGE, message],
        [
          types.SET_CONVERSATION_CAN_REPLY,
          { conversationId: 1, canReply: true },
        ],
        [types.ADD_CONVERSATION_ATTACHMENTS, message],
      ]);
    });
    it('sends correct mutations if message is not an incoming message', () => {
      const message = {
        id: 1,
        message_type: 1,
        conversation_id: 1,
      };
      actions.addMessage({ commit }, message);
      expect(commit.mock.calls).toEqual([[types.ADD_MESSAGE, message]]);
    });
  });

  describe('#markMessagesRead', () => {
    beforeEach(() => {
      vi.useFakeTimers();
    });

    it('sends correct mutations if api is successful', async () => {
      const lastSeen = new Date().getTime() / 1000;
      axios.post.mockResolvedValue({
        data: { id: 1, agent_last_seen_at: lastSeen },
      });
      await actions.markMessagesRead({ commit }, { id: 1 });
      vi.runAllTimers();
      expect(commit).toHaveBeenCalledTimes(1);
      expect(commit.mock.calls).toEqual([
        [types.UPDATE_MESSAGE_UNREAD_COUNT, { id: 1, lastSeen }],
      ]);
    });
    it('sends correct mutations if api is unsuccessful', async () => {
      axios.post.mockRejectedValue({ message: 'Incorrect header' });
      await actions.markMessagesRead({ commit }, { id: 1 });
      expect(commit.mock.calls).toEqual([]);
    });
  });

  describe('#markMessagesUnread', () => {
    it('sends correct mutations if API is successful', async () => {
      const lastSeen = new Date().getTime() / 1000;
      axios.post.mockResolvedValue({
        data: { id: 1, agent_last_seen_at: lastSeen, unread_count: 1 },
      });
      await actions.markMessagesUnread({ commit }, { id: 1 });
      vi.runAllTimers();
      expect(commit).toHaveBeenCalledTimes(1);
      expect(commit.mock.calls).toEqual([
        [
          types.UPDATE_MESSAGE_UNREAD_COUNT,
          { id: 1, lastSeen, unreadCount: 1 },
        ],
      ]);
    });
    it('sends correct mutations if API is unsuccessful', async () => {
      axios.post.mockRejectedValue({ message: 'Incorrect header' });
      await expect(
        actions.markMessagesUnread({ commit }, { id: 1 })
      ).rejects.toThrow(Error);
    });
  });

  describe('#sendEmailTranscript', () => {
    it('sends correct mutations if api is successful', async () => {
      axios.post.mockResolvedValue({});
      await actions.sendEmailTranscript(
        { commit },
        { conversationId: 1, email: 'testemail@example.com' }
      );
      expect(commit).toHaveBeenCalledTimes(0);
      expect(commit.mock.calls).toEqual([]);
    });
  });

  describe('#assignAgent', () => {
    it('sends correct mutations if assignment is successful', async () => {
      axios.post.mockResolvedValue({
        data: { id: 1, name: 'User' },
      });
      await actions.assignAgent(
        { dispatch },
        { conversationId: 1, agentId: 1, assigneeType: 'AgentBot' }
      );
      expect(dispatch).toHaveBeenCalledWith('setCurrentChatAssignee', {
        conversationId: 1,
        assignee: { id: 1, name: 'User' },
        assigneeType: 'AgentBot',
      });
    });
  });

  describe('#setCurrentChatAssignee', () => {
    it('sends correct mutations if assignment is successful', async () => {
      const payload = {
        conversationId: 1,
        assignee: { id: 1, name: 'User' },
        assigneeType: 'AgentBot',
      };
      await actions.setCurrentChatAssignee({ commit }, payload);
      expect(commit).toHaveBeenCalledTimes(1);
      expect(commit.mock.calls).toEqual([['ASSIGN_AGENT', payload]]);
    });
  });

  describe('#toggleStatus', () => {
    it('sends correct mutations if toggle status is successful', async () => {
      axios.post.mockResolvedValue({
        data: {
          payload: {
            conversation_id: 1,
            current_status: 'snoozed',
            snoozed_until: null,
          },
        },
      });
      await actions.toggleStatus(
        { commit },
        { conversationId: 1, status: 'snoozed' }
      );
      expect(commit).toHaveBeenCalledTimes(1);
      expect(commit.mock.calls).toEqual([
        [
          'CHANGE_CONVERSATION_STATUS',
          { conversationId: 1, status: 'snoozed', snoozedUntil: null },
        ],
      ]);
    });
  });

  describe('#assignTeam', () => {
    it('sends correct mutations if assignment is successful', async () => {
      axios.post.mockResolvedValue({
        data: { id: 1, name: 'Team' },
      });
      await actions.assignTeam({ commit }, { conversationId: 1, teamId: 1 });
      expect(commit).toHaveBeenCalledTimes(0);
      expect(commit.mock.calls).toEqual([]);
    });
  });

  describe('#setCurrentChatTeam', () => {
    it('sends correct mutations if assignment is successful', async () => {
      axios.post.mockResolvedValue({
        data: { id: 1, name: 'Team' },
      });
      await actions.setCurrentChatTeam(
        { commit },
        { team: { id: 1, name: 'Team' }, conversationId: 1 }
      );
      expect(commit).toHaveBeenCalledTimes(1);
      expect(commit.mock.calls).toEqual([
        ['ASSIGN_TEAM', { team: { id: 1, name: 'Team' }, conversationId: 1 }],
      ]);
    });
  });

  describe('conversation list requests', () => {
    const params = { queryData: dataToSend, page: 3 };
    let context;

    beforeEach(() => {
      const state = reactive({
        ...conversationModule.state,
        allConversations: [],
      });
      context = {
        state,
        commit: (type, payload) => mutations[type]?.(state, payload),
        dispatch,
      };
    });

    const partial = { page: null, updatedWithin: 115, assigneeType: 'all' };

    it('keeps the pending page when an empty reconnect finishes first', async () => {
      const pending = Promise.withResolvers();
      axios.get.mockReturnValueOnce(pending.promise);
      actions.updateChatListFilters(context, { page: 1, assigneeType: 'all' });
      const page = actions.fetchAllConversations(context);

      actions.updateChatListFilters(context, partial);
      axios.get.mockResolvedValueOnce({ data: { data: { payload: [] } } });
      await actions.fetchAllConversations(context);
      pending.resolve({ data: { data: dataReceived } });
      await page;

      expect(context.state.allConversations).toEqual(dataReceived.payload);
      expect(dispatch).toHaveBeenCalledWith(
        'conversationPage/setCurrentPage',
        { filter: 'all', page: 1 },
        { root: true }
      );
    });

    it('does not paginate or mark the end for an empty reconnect', async () => {
      actions.updateChatListFilters(context, partial);
      axios.get.mockResolvedValueOnce({ data: { data: { payload: [] } } });
      await actions.fetchAllConversations(context);
      expect(dispatch.mock.calls.map(([name]) => name)).not.toContain(
        'conversationPage/setEndReached'
      );
      expect(dispatch.mock.calls.map(([name]) => name)).not.toContain(
        'conversationPage/setCurrentPage'
      );
    });

    it('drops both pending responses when switching views during reconnect', async () => {
      axios.get.mockResolvedValue({ data: { data: dataReceived } });
      actions.updateChatListFilters(context, { page: 1, inboxId: 1 });
      const page = actions.fetchAllConversations(context);
      actions.updateChatListFilters(context, partial);
      const refresh = actions.fetchAllConversations(context);
      actions.updateChatListFilters(context, { page: 1, inboxId: 2 });
      axios.get.mockResolvedValueOnce({ data: { data: { payload: [] } } });
      await actions.fetchAllConversations(context);
      await Promise.all([page, refresh]);
      expect(context.state.allConversations).toEqual([]);
      expect(axios.get.mock.calls[2][1].params.updated_within).toBeUndefined();
    });

    it('retries a failed reconnect as a full first page', async () => {
      actions.updateChatListFilters(context, partial);
      axios.get.mockRejectedValueOnce(new Error('offline'));
      await actions.fetchAllConversations(context);
      actions.updateChatListFilters(context, { updatedWithin: null });
      axios.get.mockResolvedValueOnce({ data: { data: dataReceived } });
      await actions.retryConversationList(context);
      expect(axios.get.mock.calls[1][1].params).toMatchObject({
        page: 1,
        assignee_type: 'all',
        updated_within: undefined,
      });
    });

    it.each([
      ['page', 'reconnect'],
      ['reconnect', 'page'],
    ])(
      'shows one error and retries in full when %s and then %s fail',
      async first => {
        const page = Promise.withResolvers();
        const refresh = Promise.withResolvers();
        axios.get
          .mockReturnValueOnce(page.promise)
          .mockReturnValueOnce(refresh.promise);
        actions.updateChatListFilters(context, { page: 2 });
        const requests = [actions.fetchAllConversations(context)];
        actions.updateChatListFilters(context, partial);
        requests.push(actions.fetchAllConversations(context));

        const order = first === 'page' ? [page, refresh] : [refresh, page];
        order.forEach(request => request.reject(new Error('offline')));
        await Promise.all(requests);
        expect(context.state.listLoadFailed).toBe(true);
        expect(context.state.listLoadingStatus).toBe(false);

        axios.get.mockResolvedValueOnce({ data: { data: dataReceived } });
        await actions.retryConversationList(context);
        expect(axios.get.mock.calls[2][1].params).toMatchObject({ page: 1 });
        expect(context.state.listLoadFailed).toBe(false);
        expect(context.state.allConversations).toEqual(dataReceived.payload);
      }
    );

    it('stays idle and ignores pending rows when a folder is missing', async () => {
      axios.get.mockResolvedValueOnce({ data: { data: dataReceived } });
      const page = actions.fetchAllConversations(context);
      actions.emptyAllConversations(context);
      await page;
      expect(context.state.allConversations).toEqual([]);
      expect(context.state.listLoadingStatus).toBe(false);
    });

    it('retries the failed filter or folder once with the same query and page', async () => {
      axios.post.mockRejectedValueOnce(new Error('offline'));
      await expect(
        actions.fetchFilteredConversations(context, params)
      ).rejects.toThrow('offline');
      expect(context.state.listLoadFailed).toBe(true);
      expect(context.state.listLoadingStatus).toBe(false);

      axios.post.mockResolvedValueOnce({ data: dataReceived });
      const retry = actions.retryConversationList(context);
      expect(context.state.listLoadFailed).toBe(false);
      expect(context.state.listLoadingStatus).toBe(true);
      expect(actions.retryConversationList(context)).toBe(false);
      await retry;
      expect(axios.post).toHaveBeenCalledTimes(2);
      expect(axios.post.mock.calls[1]).toEqual(axios.post.mock.calls[0]);
      expect(context.state.allConversations).toEqual(dataReceived.payload);
    });

    it('ignores an earlier failure while the filter is loading', async () => {
      const pending = Promise.withResolvers();
      axios.get.mockRejectedValueOnce(new Error('offline'));
      axios.post.mockReturnValueOnce(pending.promise);
      const old = actions.fetchAllConversations(context);
      const latest = actions.fetchFilteredConversations(context, params);
      await old;
      expect(context.state.listLoadingStatus).toBe(true);
      expect(context.state.listLoadFailed).toBe(false);
      pending.resolve({ data: dataReceived });
      await latest;
      expect(context.state.listLoadFailed).toBe(false);
      expect(context.state.allConversations).toEqual(dataReceived.payload);
    });

    it('keeps ordinary results when an older filter fails late', async () => {
      const pending = Promise.withResolvers();
      axios.post.mockReturnValueOnce(pending.promise);
      const old = actions.fetchFilteredConversations(context, params);
      axios.get.mockResolvedValueOnce({ data: { data: dataReceived } });
      await actions.fetchAllConversations(context);
      pending.reject(new Error('offline'));
      expect(await old).toBe(false);
      expect(context.state.listLoadFailed).toBe(false);
      expect(context.state.listLoadingStatus).toBe(false);
      expect(context.state.allConversations).toEqual(dataReceived.payload);
    });

    it('ignores late filtered rows and pagination after a newer failure', async () => {
      const pending = Promise.withResolvers();
      axios.post.mockReturnValueOnce(pending.promise);
      const old = actions.fetchFilteredConversations(context, params);
      axios.get.mockRejectedValueOnce(new Error('offline'));
      await actions.fetchAllConversations(context);
      pending.resolve({ data: dataReceived });
      await old;
      expect(context.state.allConversations).toEqual([]);
      expect(context.state.listLoadFailed).toBe(true);
      expect(dispatch).not.toHaveBeenCalled();
    });
  });

  describe('#fetchFilteredConversations', () => {
    it('fetches filtered conversations with a mock commit', async () => {
      axios.post.mockResolvedValue({
        data: dataReceived,
      });
      await actions.fetchFilteredConversations(
        { commit, dispatch, state: {} },
        dataToSend
      );
      expect(commit).toHaveBeenCalledTimes(4);
      expect(commit.mock.calls).toEqual([
        ['SET_LIST_LOADING_STATUS', { params: dataToSend, filtered: true }],
        ['SET_ALL_CONVERSATION', dataReceived.payload],
        ['CLEAR_LIST_LOADING_STATUS', false],
        [
          `contacts/${types.SET_CONTACTS}`,
          dataReceived.payload.map(chat => chat.meta.sender),
        ],
      ]);
    });

    it('marks the list as failed and rethrows if the request fails', async () => {
      axios.post.mockRejectedValue(new Error('Request failed'));
      await expect(
        actions.fetchFilteredConversations({ commit, state: {} }, dataToSend)
      ).rejects.toThrow('Request failed');
      expect(commit.mock.calls).toEqual([
        ['SET_LIST_LOADING_STATUS', { params: dataToSend, filtered: true }],
        ['SET_LIST_LOAD_FAILED'],
      ]);
    });
  });

  describe('#setConversationFilter', () => {
    it('commits the correct mutation and sets filter state', () => {
      const filters = [
        {
          attribute_key: 'status',
          filter_operator: 'equal_to',
          values: [{ id: 'snoozed', name: 'Snoozed' }],
          query_operator: 'and',
        },
      ];
      actions.setConversationFilters({ commit }, filters);
      expect(commit.mock.calls).toEqual([
        [types.SET_CONVERSATION_FILTERS, filters],
      ]);
    });
  });

  describe('#clearConversationFilter', () => {
    it('commits the correct mutation and clears filter state', () => {
      actions.clearConversationFilters({ commit });
      expect(commit.mock.calls).toEqual([[types.CLEAR_CONVERSATION_FILTERS]]);
    });
  });

  describe('#updateConversationLastActivity', () => {
    it('sends correct action', async () => {
      await actions.updateConversationLastActivity(
        { commit },
        { conversationId: 1, lastActivityAt: 12121212 }
      );
      expect(commit.mock.calls).toEqual([
        [
          'UPDATE_CONVERSATION_LAST_ACTIVITY',
          { conversationId: 1, lastActivityAt: 12121212 },
        ],
      ]);
    });
  });

  describe('#setChatSortFilter', () => {
    it('sends correct action', async () => {
      await actions.setChatSortFilter(
        { commit },
        { data: 'sort_on_created_at' }
      );
      expect(commit.mock.calls).toEqual([
        ['CHANGE_CHAT_SORT_FILTER', { data: 'sort_on_created_at' }],
      ]);
    });
  });
});

describe('#sendMessageWithData when events come out of order', () => {
  const run = async (id, { socket, response }) => {
    const pending = { id, echo_id: id, conversation_id: 1, content: 'hi' };
    const state = {
      allConversations: [
        { id: 1, messages: [{ ...pending, status: 'failed' }] },
      ],
      selectedChatId: null,
      attachments: {},
    };
    const apply = (type, payload) => mutations[type]?.(state, payload);
    const answer = async () => {
      if (socket) apply(types.ADD_MESSAGE, socket);
      if (!response) throw new Error('Network Error');
      return { data: response };
    };
    axios.mockImplementation(answer); // отправка
    axios.post.mockImplementation(answer); // повтор
    await actions.sendMessageWithData({ commit: apply, state }, pending);
    return state.allConversations[0].messages.map(m => [m.id, m.status]);
  };
  const row = status => ({
    id: 7,
    conversation_id: 1,
    status,
    content_attributes: { client_echo_id: 'temp' },
  });

  it('keeps a delivery failure that overtook the server answer', async () => {
    const messages = await run('temp', {
      socket: row('failed'),
      response: { ...row('sent'), echo_id: 'temp' },
    });
    expect(messages).toEqual([[7, 'failed']]);
  });

  it('believes the server when it answers that delivery failed', async () => {
    const messages = await run('temp', {
      socket: row('sent'),
      response: { ...row('failed'), echo_id: 'temp' },
    });
    expect(messages).toEqual([[7, 'failed']]);
  });

  it('keeps a delivered retry when only its answer is lost', async () => {
    expect(await run(7, { socket: row('sent') })).toEqual([[7, 'sent']]);
  });

  it('marks the message as sent or failed when no socket event came', async () => {
    expect(await run('temp', { response: row('sent') })).toEqual([[7, 'sent']]);
    expect(await run('temp', {})).toEqual([['temp', 'failed']]);
  });
});

describe('#deleteMessage', () => {
  it('sends correct actions if API is success', async () => {
    const [conversationId, messageId] = [1, 1];
    axios.delete.mockResolvedValue({
      data: { id: 1, content: 'deleted' },
    });
    await actions.deleteMessage({ commit }, { conversationId, messageId });
    expect(commit.mock.calls).toEqual([
      [types.ADD_MESSAGE, { id: 1, content: 'deleted' }],
      [types.DELETE_CONVERSATION_ATTACHMENTS, { id: 1, content: 'deleted' }],
    ]);
  });
  it('sends no actions if API is error', async () => {
    const [conversationId, messageId] = [1, 1];
    axios.delete.mockRejectedValue({ message: 'Incorrect header' });
    await expect(
      actions.deleteMessage({ commit }, { conversationId, messageId })
    ).rejects.toThrow(Error);
    expect(commit.mock.calls).toEqual([]);
  });

  describe('#deleteConversation', () => {
    it('send correct actions if API is success', async () => {
      axios.delete.mockResolvedValue({
        data: { id: 1 },
      });
      await actions.deleteConversation({ commit, dispatch }, 1);
      expect(commit.mock.calls).toEqual([[types.DELETE_CONVERSATION, 1]]);
      expect(dispatch.mock.calls).toEqual([
        ['conversationStats/get', {}, { root: true }],
      ]);
    });

    it('send no actions if API is error', async () => {
      axios.delete.mockRejectedValue({ message: 'Incorrect header' });
      await expect(
        actions.deleteConversation({ commit, dispatch }, 1)
      ).rejects.toThrow(Error);
      expect(commit.mock.calls).toEqual([]);
      expect(dispatch.mock.calls).toEqual([]);
    });
  });

  describe('#updateCustomAttributes', () => {
    it('update conversation custom attributes', async () => {
      axios.post.mockResolvedValue({
        data: { custom_attributes: { order_d: '1001' } },
      });
      await actions.updateCustomAttributes(
        { commit },
        {
          conversationId: 1,
          customAttributes: { order_d: '1001' },
        }
      );
      expect(commit.mock.calls).toEqual([
        [
          types.UPDATE_CONVERSATION_CUSTOM_ATTRIBUTES,
          {
            conversationId: 1,
            customAttributes: { order_d: '1001' },
          },
        ],
      ]);
    });
  });
});

describe('#addMentions', () => {
  it('does not send mutations if the view is not mentions', () => {
    actions.addMentions(
      { commit, dispatch, rootState: { route: { name: 'home' } } },
      { id: 1 }
    );
    expect(commit.mock.calls).toEqual([]);
    expect(dispatch.mock.calls).toEqual([]);
  });

  it('send mutations if the view is mentions', () => {
    actions.addMentions(
      {
        dispatch,
        rootState: { route: { name: 'conversation_mentions' } },
      },
      { id: 1, meta: { sender: { id: 1 } } }
    );
    expect(dispatch.mock.calls).toEqual([
      ['updateConversation', { id: 1, meta: { sender: { id: 1 } } }],
    ]);
  });

  it('#syncActiveConversationMessages', async () => {
    const conversations = [
      {
        id: 1,
        messages: [
          {
            id: 1,
            content: 'Hello',
          },
        ],
        meta: { sender: { id: 1, name: 'john-doe' } },
        inbox_id: 1,
      },
    ];
    axios.get.mockResolvedValue({
      data: {
        payload: [{ id: 2, content: 'Welcome' }],
        meta: {
          agent_last_seen_at: '2023-04-20T05:22:42.990Z',
        },
      },
    });
    await actions.syncActiveConversationMessages(
      {
        commit,
        dispatch,
        state: {
          allConversations: conversations,
          syncConversationsMessages: {
            1: 1,
          },
        },
      },
      { conversationId: 1 }
    );
    expect(commit.mock.calls).toEqual([
      [
        'conversationMetadata/SET_CONVERSATION_METADATA',
        {
          id: 1,
          data: {
            agent_last_seen_at: '2023-04-20T05:22:42.990Z',
          },
        },
      ],
      [
        'SET_MISSING_MESSAGES',
        {
          id: 1,
          data: [
            { id: 1, content: 'Hello' },
            { id: 2, content: 'Welcome' },
          ],
        },
      ],
      [
        'SET_LAST_MESSAGE_ID_FOR_SYNC_CONVERSATION',
        { conversationId: 1, messageId: null },
      ],
    ]);
  });

  describe('#fetchAllAttachments', () => {
    it('fetches all attachments', async () => {
      axios.get.mockResolvedValue({
        data: {
          payload: [
            {
              id: 1,
              message_id: 1,
              file_type: 'image',
              data_url: '',
              thumb_url: '',
            },
          ],
        },
      });
      await actions.fetchAllAttachments({ commit }, 1);
      expect(commit.mock.calls).toEqual([
        [
          types.SET_ALL_ATTACHMENTS,
          {
            id: 1,
            data: [
              {
                id: 1,
                message_id: 1,
                file_type: 'image',
                data_url: '',
                thumb_url: '',
              },
            ],
          },
        ],
      ]);
    });
  });

  describe('#setContextMenuChatId', () => {
    it('sets the context menu chat id', () => {
      actions.setContextMenuChatId({ commit }, 1);
      expect(commit.mock.calls).toEqual([[types.SET_CONTEXT_MENU_CHAT_ID, 1]]);
    });
  });

  describe('#setChatListFilters', () => {
    it('set chat list filters', () => {
      const filters = {
        inboxId: 1,
        assigneeType: 'me',
        status: 'open',
        sortBy: 'created_at',
        page: 1,
        labels: ['label'],
        teamId: 1,
        conversationType: 'mention',
      };
      actions.setChatListFilters({ commit }, filters);
      expect(commit.mock.calls).toEqual([
        [types.SET_CHAT_LIST_FILTERS, filters],
      ]);
    });
  });

  describe('#updateChatListFilters', () => {
    it('update chat list filters', () => {
      actions.updateChatListFilters({ commit }, { updatedWithin: 20 });
      expect(commit.mock.calls).toEqual([
        [types.UPDATE_CHAT_LIST_FILTERS, { updatedWithin: 20 }],
      ]);
    });
  });

  describe('#setActiveChat', () => {
    it('should commit SET_CHAT_DATA_FETCHED with conversation ID after fetch', async () => {
      const localCommit = vi.fn();
      const localDispatch = vi.fn().mockResolvedValue();
      const data = { id: 42, messages: [{ id: 100 }] };

      await actions.setActiveChat(
        { commit: localCommit, dispatch: localDispatch },
        { data, after: 99 }
      );

      expect(localCommit.mock.calls).toEqual([
        [types.SET_CURRENT_CHAT_WINDOW, data],
        [types.CLEAR_ALL_MESSAGES_LOADED, 42],
        [types.SET_CHAT_DATA_FETCHED, 42],
      ]);
      expect(localDispatch).toHaveBeenCalledWith('fetchPreviousMessages', {
        after: 99,
        before: 100,
        conversationId: 42,
      });
    });

    it('never uses an unsent reply as a history marker', async () => {
      const localCommit = vi.fn();
      const localDispatch = vi.fn().mockResolvedValue();
      const messages = [{ id: '3f-a' }, { id: 100 }, { id: 101 }, { id: '4f' }];
      const chat = { id: 42, messages };
      const context = {
        commit: localCommit,
        dispatch: localDispatch,
        state: { allConversations: [chat] },
      };
      await actions.setActiveChat(context, { data: chat });
      expect(localDispatch.mock.calls[0][1].before).toBe(100);
      await actions.setConversationLastMessageId(context, {
        conversationId: 42,
      });
      expect(localCommit).toHaveBeenLastCalledWith(
        types.SET_LAST_MESSAGE_ID_IN_SYNC_CONVERSATION,
        { conversationId: 42, messageId: 101 }
      );
    });

    it('should not dispatch fetchPreviousMessages if dataFetched is already set', async () => {
      const localCommit = vi.fn();
      const localDispatch = vi.fn();
      const data = { id: 42, messages: [{ id: 100 }], dataFetched: true };

      await actions.setActiveChat(
        { commit: localCommit, dispatch: localDispatch },
        { data }
      );

      expect(localCommit.mock.calls).toEqual([
        [types.SET_CURRENT_CHAT_WINDOW, data],
        [types.CLEAR_ALL_MESSAGES_LOADED, 42],
      ]);
      expect(localDispatch).not.toHaveBeenCalled();
    });

    it('should commit SET_CHAT_DATA_FETCHED by ID, not mutate the data object directly (race condition fix)', async () => {
      const localCommit = vi.fn();
      const localDispatch = vi.fn().mockResolvedValue();
      const data = { id: 42, messages: [{ id: 100 }] };

      await actions.setActiveChat(
        { commit: localCommit, dispatch: localDispatch },
        { data }
      );

      // The action must NOT set dataFetched on the data object directly
      expect(data.dataFetched).toBeUndefined();

      // Instead it commits a mutation that finds the conversation by ID in the store
      expect(localCommit).toHaveBeenCalledWith(types.SET_CHAT_DATA_FETCHED, 42);
    });
  });

  describe('#getInboxCaptainAssistantById', () => {
    it('fetches inbox assistant by id', async () => {
      axios.get.mockResolvedValue({
        data: {
          id: 1,
          name: 'Assistant',
          description: 'Assistant description',
        },
      });
      await actions.getInboxCaptainAssistantById({ commit }, 1);
      expect(commit.mock.calls).toEqual([
        [
          types.SET_INBOX_CAPTAIN_ASSISTANT,
          { id: 1, name: 'Assistant', description: 'Assistant description' },
        ],
      ]);
    });
  });
});
