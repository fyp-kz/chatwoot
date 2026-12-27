# Пишет, пока идёт копия: сообщения, файлы и удаление файлов. По docker stop доделывает начатое:
# убитый между строкой и файлом Rails оставил бы настоящую потерю.
stop = false
trap('TERM') { stop = true }
conversations = Conversation.order(:id).to_a   # по кругу: в одном диалоге не больше 200 сообщений в минуту
old = ActiveStorage::Blob.where(filename: 'junk.txt').order(:id).to_a
(0..).each do |i|
  break if stop

  conversation = conversations[i % conversations.size]
  message = conversation.messages.new(account_id: conversation.account_id, inbox_id: conversation.inbox_id,
                                      message_type: :incoming, content: "во время копии #{i}", sender: conversation.contact)
  file = message.attachments.new(account_id: message.account_id, file_type: :file)
  file.file.attach(io: StringIO.new(SecureRandom.random_bytes(50_000)), filename: "live#{i}.pdf", content_type: 'application/pdf')
  message.save!
  old.shift&.purge
end
