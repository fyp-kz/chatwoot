import { shallowMount } from '@vue/test-utils';
import { createStore } from 'vuex';
import UserMessage from '../UserMessage.vue';

const mountFailed = message => {
  const store = createStore({
    getters: { 'appConfig/getWidgetColor': () => '#000' },
  });
  store.dispatch = vi.fn();
  const wrapper = shallowMount(UserMessage, {
    props: { message: { id: 'tmp1', status: 'failed', ...message } },
    global: { plugins: [store], mocks: { $t: key => key } },
  });
  return { wrapper, store };
};

describe('UserMessage retry', () => {
  it('shows a worded button that resends the text', async () => {
    const { wrapper, store } = mountFailed({ content: 'hi' });
    const button = wrapper.find('button');
    expect(button.text()).toBe('COMPONENTS.MESSAGE_BUBBLE.RETRY');
    await button.trigger('click');
    expect(store.dispatch).toBeCalledWith('conversation/sendMessageWithData', {
      message: wrapper.props('message'),
    });
  });

  it('resends the same file under the same id', async () => {
    const file = new File(['x'], 'x.png');
    const { wrapper, store } = mountFailed({
      replyTo: 5,
      attachments: [{ file, file_type: 'image', data_url: 'blob:x' }],
    });
    await wrapper.find('button').trigger('click');
    expect(store.dispatch).toBeCalledWith('conversation/sendAttachment', {
      id: 'tmp1',
      replyTo: 5,
      attachment: { file, fileType: 'image', thumbUrl: 'blob:x' },
    });
  });
});
