import type { Register } from 'claude-code'

// A block that starts with one of these is not a plain paragraph: a bullet before it would break its markdown.
const NOT_PARAGRAPH = /^\s*([#>|`~]|[-*+]\s|\d+[.)]\s|<)/

export const register: Register = (on) => {
  // The bullet Claude Code draws before a reply: ⏺ on macOS, ● everywhere else.
  let bullet = '●'

  on('session.start', async ($, e, next) => {
    const started = await next(e)
    const { platform } = await $.session.info()
    bullet = platform === 'macos' ? '⏺' : '●'
    $.ui.invalidate('ui.render')
    return started
  })

  // An own AssistantMessage tree is drawn in place of the whole row - the bullet and the 2-column gutter included -
  // so the Markdown starts at column 0.
  on('ui.render', { component: 'AssistantMessage' }, ($, e, next) => {
    if (e.surface !== 'terminal' || e.props.isSummary) return next(e)
    const { Box, Text, Markdown } = $.ui.resolve(e)
    const { text, isFirstOfReply } = e.props

    if (!isFirstOfReply) return <Markdown text={text} />

    if (NOT_PARAGRAPH.test(text)) {
      return (
        <Box flexDirection="column">
          <Text>{bullet}</Text>
          <Markdown text={text} />
        </Box>
      )
    }

    return <Markdown text={`${bullet} ${text}`} />
  })
}
