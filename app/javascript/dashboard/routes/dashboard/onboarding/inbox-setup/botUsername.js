const LATIN = {
  а: 'a', ә: 'a', б: 'b', в: 'v', г: 'g', ғ: 'g', д: 'd', е: 'e', ё: 'e',
  ж: 'zh', з: 'z', и: 'i', й: 'i', к: 'k', қ: 'k', л: 'l', м: 'm', н: 'n',
  ң: 'n', о: 'o', ө: 'o', п: 'p', р: 'r', с: 's', т: 't', у: 'u', ұ: 'u',
  ү: 'u', ф: 'f', х: 'h', һ: 'h', ц: 'ts', ч: 'ch', ш: 'sh', щ: 'sch',
  ъ: '', ы: 'y', і: 'i', ь: '', э: 'e', ю: 'yu', я: 'ya',
}; // prettier-ignore

// Адрес бота по правилам Telegram: латиница, 5–32 знака, начинается с буквы, в конце bot.
// Номер кабинета делает его почти наверняка свободным.
export const suggestBotUsername = (businessName, accountId) => {
  const slug = [...businessName.toLowerCase()]
    .map(letter => LATIN[letter] ?? letter)
    .join('')
    .replace(/[^a-z0-9]+/g, '_')
    .replace(/^[^a-z]+/, '')
    .slice(0, 18)
    .replace(/_+$/, '');
  return `${slug || 'shop'}_${accountId}_bot`;
};
