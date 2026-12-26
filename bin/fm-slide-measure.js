(() => {
  'use strict'

  const LIMITS = Object.freeze({
    slideWidth: 1920,
    slideShape: 16 / 9,
    shapeTolerance: 0.01,
    sizeTolerance: 0.01,
    smallest: 28,
    body: 36,
    items: 4,
    contrast: 4.5,
    outside: 1,
    spillOfFont: 0.25,
    spillWide: 1,
    hueChannels: 48,
    hueDegrees: 15,
    reports: 500,
  })
  const NOT_BODY = 'footer, figcaption, th, td, small, svg'
  const NOT_TEXT = 'script, style, noscript, template, title, desc'
  const PICTURES = 'img, video, canvas, picture, image'
  const LOAD_DIRECTIVE = /^(default|img|font|style|media)-src/
  const LOAD_FAULT = 'a picture or a file does not load'
  const WHITE = Object.freeze([255, 255, 255])

  const nonce = document.currentScript.nonce
  const encode = btoa.bind(window)
  const toJson = JSON.stringify.bind(JSON)
  const faults = []
  const reach = (step) => document.documentElement.setAttribute(`data-fm-step-${nonce}`, step)

  reach('script started')

  addEventListener(
    'error',
    (event) => faults.push(event.target === window ? 'an error in the measurement' : LOAD_FAULT),
    true,
  )
  addEventListener('securitypolicyviolation', (event) => {
    if (LOAD_DIRECTIVE.test(event.effectiveDirective)) faults.push(LOAD_FAULT)
  })

  const painter = document.createElement('canvas').getContext('2d', { willReadFrequently: true })

  const rgba = (colour) => {
    painter.clearRect(0, 0, 1, 1)
    painter.fillStyle = 'transparent'
    painter.fillStyle = colour
    painter.fillRect(0, 0, 1, 1)
    const [red, green, blue, alpha] = painter.getImageData(0, 0, 1, 1).data
    return { rgb: [red, green, blue], alpha: alpha / 255 }
  }

  const mix = (below, rgb, alpha) => below.map((value, index) => value * (1 - alpha) + rgb[index] * alpha)

  const luminance = (rgb) => {
    const [red, green, blue] = rgb.map((value) => {
      const channel = value / 255
      return channel <= 0.04045 ? channel / 12.92 : ((channel + 0.055) / 1.055) ** 2.4
    })
    return 0.2126 * red + 0.7152 * green + 0.0722 * blue
  }

  const contrastOf = (first, second) => {
    const [light, dark] = [luminance(first), luminance(second)].sort((a, b) => b - a)
    return (light + 0.05) / (dark + 0.05)
  }

  const visible = (element) =>
    element.checkVisibility({
      checkOpacity: true,
      checkVisibilityCSS: true,
      opacityProperty: true,
      visibilityProperty: true,
    })

  const factorOf = (matrix) => Math.sqrt(Math.abs(matrix.a * matrix.d - matrix.b * matrix.c))

  const cssFactor = (element) => {
    const style = getComputedStyle(element)
    const moved = style.transform === 'none' ? 1 : factorOf(new DOMMatrixReadOnly(style.transform))
    const [across, down = across] = style.scale === 'none' ? [1] : style.scale.split(' ').map(Number)
    return moved * Math.sqrt(Math.abs(across * down)) * (Number(style.zoom) || 1)
  }

  const scaleOf = (element) => {
    let scale = 1
    let node = element
    while (node) {
      if (node.ownerSVGElement) {
        const matrix = node.getCTM ? node.getCTM() : null
        scale *= matrix ? factorOf(matrix) : 1
        node = node.ownerSVGElement
      } else {
        scale *= cssFactor(node)
        node = node.parentElement
      }
    }
    return scale
  }

  const opacityOf = (element) => {
    let opacity = 1
    for (let node = element; node; node = node.parentElement) opacity *= Number(getComputedStyle(node).opacity)
    return opacity
  }

  const elementsOf = (slide) => [slide, ...slide.querySelectorAll('*')]

  const textNodesOf = (slide) => {
    const walker = document.createTreeWalker(slide, NodeFilter.SHOW_TEXT)
    const found = []
    while (walker.nextNode()) {
      const node = walker.currentNode
      const element = node.parentElement
      if (node.data.trim() && !element.closest(NOT_TEXT) && visible(element)) found.push({ element, node })
    }
    return found
  }

  const hasWords = (content) =>
    content !== 'none' &&
    content !== 'normal' &&
    /["']\s*[^"'\s]|counter|attr\(/.test(content.replace(/url\([^)]*\)/g, ''))

  const styleTextsOf = (slide) =>
    elementsOf(slide)
      .filter((element) => !element.closest(NOT_TEXT) && visible(element))
      .flatMap((element) =>
        ['::before', '::after']
          .map((pseudo) => getComputedStyle(element, pseudo))
          .filter((style) => hasWords(style.content) && style.display !== 'none' && style.visibility !== 'hidden')
          .map((style) => ({ element, style, text: style.content })),
      )

  const textsOf = (slide) => [
    ...textNodesOf(slide).map(({ element, node }) => ({
      element,
      style: getComputedStyle(element),
      text: node.data.trim(),
    })),
    ...styleTextsOf(slide),
  ]

  const defect = (slide, report, value, text = '') => ({ slide, report, value: String(value), text: text.slice(0, 80) })

  const titleDefects = (slide, number) => {
    const titles = slide.querySelectorAll('h1').length
    return titles === 1 ? [] : [defect(number, 'title', titles)]
  }

  const sizeDefects = (texts, unit, number) =>
    texts.flatMap(({ element, style, text }) => {
      const shown = parseFloat(style.fontSize) * scaleOf(element) * unit
      const below = (limit) => shown < limit - LIMITS.sizeTolerance
      const value = Math.round(shown * 10) / 10
      return [
        ...(below(LIMITS.smallest) ? [defect(number, 'smallest', value, text)] : []),
        ...(below(LIMITS.body) && !element.closest(NOT_BODY) ? [defect(number, 'body', value, text)] : []),
      ]
    })

  const itemDefects = (slide, number) =>
    [...slide.querySelectorAll('ul, ol')]
      .filter((list) => !list.parentElement.closest('ul, ol'))
      .map((list) => ({ list, count: [...list.querySelectorAll('li')].filter(visible).length }))
      .filter(({ count }) => count > LIMITS.items)
      .map(({ list, count }) => defect(number, 'items', count, list.textContent.trim()))

  const linesOf = (node) => {
    const range = document.createRange()
    range.selectNodeContents(node)
    return [...range.getClientRects()].filter((line) => line.width > 0 && line.height > 0)
  }

  const outsideDefects = (slide, nodes, unit, number) => {
    const box = slide.getBoundingClientRect()
    return nodes.flatMap(({ node }) => {
      const distance = Math.max(
        0,
        ...linesOf(node).map(
          (line) =>
            unit * Math.max(box.left - line.left, line.right - box.right, box.top - line.top, line.bottom - box.bottom),
        ),
      )
      return distance > LIMITS.outside ? [defect(number, 'outside', Math.round(distance), node.data.trim())] : []
    })
  }

  const spillDefects = (slide, unit, number) =>
    elementsOf(slide)
      .filter((element) => element instanceof HTMLElement && element.clientHeight > 0 && visible(element))
      .flatMap((element) => {
        const high = element.scrollHeight - element.clientHeight
        const wide = (element.scrollWidth - element.clientWidth) * scaleOf(element) * unit
        const tooHigh = high > LIMITS.spillOfFont * parseFloat(getComputedStyle(element).fontSize)
        const tooWide = wide > LIMITS.spillWide
        if (!tooHigh && !tooWide) return []
        return [defect(number, 'spill', Math.round(tooHigh ? high : wide), element.textContent.trim())]
      })

  const canvasColour = () => {
    const own = [document.documentElement, document.body]
      .map((node) => rgba(getComputedStyle(node).backgroundColor))
      .find((colour) => colour.alpha > 0)
    return own ? mix(WHITE, own.rgb, own.alpha) : WHITE
  }

  const groundOf = (stack) => {
    const layers = []
    for (const node of stack) {
      const style = getComputedStyle(node)
      const shape = node instanceof SVGGeometryElement
      const paint = shape ? style.fill : style.backgroundColor
      if (node.matches(PICTURES) || style.backgroundImage !== 'none' || paint.startsWith('url(')) return null
      if (paint === 'none') continue
      const colour = rgba(paint)
      const alpha = colour.alpha * opacityOf(node) * (shape ? Number(style.fillOpacity) : 1)
      if (alpha > 0) layers.push({ rgb: colour.rgb, alpha })
      if (alpha >= 1) break
    }
    return layers.reduceRight((below, layer) => mix(below, layer.rgb, layer.alpha), canvasColour())
  }

  const inkOf = (element) => {
    const style = getComputedStyle(element)
    const drawing = element instanceof SVGElement
    const paint = drawing ? style.fill : style.webkitTextFillColor || style.color
    if (paint === 'none' || paint.startsWith('url(')) return null
    const colour = rgba(paint)
    return { rgb: colour.rgb, alpha: colour.alpha * opacityOf(element) * (drawing ? Number(style.fillOpacity) : 1) }
  }

  const groundsUnder = (element, node) => {
    const box = element.getBoundingClientRect()
    scrollTo({
      left: scrollX + box.left + box.width / 2 - innerWidth / 2,
      top: scrollY + box.top + box.height / 2 - innerHeight / 2,
      behavior: 'instant',
    })
    return linesOf(node).flatMap((line) =>
      [0.1, 0.5, 0.9].flatMap((part) => {
        const stack = document.elementsFromPoint(line.left + line.width * part, line.top + line.height / 2)
        const start = stack.indexOf(element)
        return start < 0 ? [] : [groundOf(stack.slice(start))]
      }),
    )
  }

  const contrastDefects = (nodes, number) =>
    nodes.flatMap(({ element, node }) => {
      const ink = inkOf(element)
      if (!ink) return []
      const grounds = groundsUnder(element, node)
      if (grounds.length === 0) return [defect(number, 'contrast', 'not measured', node.data.trim())]
      if (grounds.includes(null)) return [defect(number, 'ground', 'picture', node.data.trim())]
      const lowest = Math.min(...grounds.map((ground) => contrastOf(mix(ground, ink.rgb, ink.alpha), ground)))
      return lowest < LIMITS.contrast ? [defect(number, 'contrast', lowest.toFixed(2), node.data.trim())] : []
    })

  const hueOf = ([red, green, blue]) => {
    const high = Math.max(red, green, blue)
    const spread = high - Math.min(red, green, blue)
    if (spread < LIMITS.hueChannels) return null
    if (high === red) return (60 * ((green - blue) / spread) + 360) % 360
    if (high === green) return 60 * ((blue - red) / spread) + 120
    return 60 * ((red - green) / spread) + 240
  }

  const paintsOf = (element) => {
    const style = getComputedStyle(element)
    const writes = [...element.childNodes].some((node) => node.nodeType === Node.TEXT_NODE && node.data.trim())
    const borders = ['Top', 'Right', 'Bottom', 'Left']
      .filter((side) => parseFloat(style[`border${side}Width`]) > 0)
      .map((side) => style[`border${side}Color`])
    const drawn = element instanceof SVGGeometryElement ? [style.fill, style.stroke] : []
    const written = element instanceof SVGElement ? style.fill : style.color
    return [...(writes ? [written] : []), style.backgroundColor, ...borders, ...drawn]
  }

  const huesOf = (slide, styled) =>
    [...elementsOf(slide).filter(visible).flatMap(paintsOf), ...styled.map(({ style }) => style.color)]
      .filter((paint) => paint !== 'none' && !paint.startsWith('url('))
      .map(rgba)
      .filter((colour) => colour.alpha > 0)
      .map((colour) => hueOf(colour.rgb))
      .filter((hue) => hue !== null)

  const near = (first, second) => {
    const distance = Math.abs(first - second)
    return Math.min(distance, 360 - distance) <= LIMITS.hueDegrees
  }

  const accentDefects = (slides) => {
    const groups = []
    slides.forEach((slide, index) => {
      for (const hue of huesOf(slide, styleTextsOf(slide))) {
        if (!groups.some((group) => near(group.hue, hue))) groups.push({ hue, number: index + 1 })
      }
    })
    return groups.length > 1 ? [defect(groups[1].number, 'accent', groups.length)] : []
  }

  const familyOf = (style) =>
    style.fontFamily
      .split(',')[0]
      .trim()
      .replace(/^["']|["']$/g, '')
      .toLowerCase()

  const fontDefects = (textsBySlide) => {
    const families = new Map()
    textsBySlide.forEach((texts, index) => {
      for (const { style, text } of texts) {
        const family = familyOf(style)
        if (!families.has(family)) families.set(family, { number: index + 1, text })
      }
    })
    if (families.size <= 1) return []
    const [, second] = [...families.values()]
    return [defect(second.number, 'font', families.size, second.text)]
  }

  const stylesOfAll = () =>
    [...document.querySelectorAll('*')].flatMap((element) =>
      [null, '::before', '::after'].map((pseudo) => ({ element, style: getComputedStyle(element, pseudo) })),
    )

  const numberOf = (slides, element) => Math.max(1, slides.indexOf(element.closest('section.slide')) + 1)

  const gradientDefects = (slides) => {
    const inStyles = stylesOfAll().filter(({ style }) =>
      [style.backgroundImage, style.borderImageSource, style.listStyleImage, style.maskImage].some((value) =>
        String(value).includes('gradient('),
      ),
    )
    const inDrawings = [...document.querySelectorAll('linearGradient, radialGradient')].map((element) => ({ element }))
    const counts = new Map()
    for (const { element } of [...inStyles, ...inDrawings]) {
      const number = numberOf(slides, element)
      counts.set(number, (counts.get(number) || 0) + 1)
    }
    return [...counts].map(([number, count]) => defect(number, 'gradient', count))
  }

  const animationDefects = (slides) =>
    stylesOfAll()
      .filter(
        ({ style }) =>
          style.animationName !== 'none' &&
          style.animationIterationCount.split(',').some((count) => count.trim() === 'infinite' || Number(count) > 1),
      )
      .map(({ element, style }) =>
        defect(numberOf(slides, element), 'animation', style.animationIterationCount, element.textContent.trim()),
      )

  const slideFault = (slide, number) => {
    if (!visible(slide) || !['static', 'relative'].includes(getComputedStyle(slide).position)) {
      return `slide ${number} is hidden or not in the normal flow`
    }
    const { width, height } = slide.getBoundingClientRect()
    const shaped = width > 0 && Math.abs(width / height - LIMITS.slideShape) <= LIMITS.shapeTolerance
    return shaped ? null : `slide ${number} does not have the shape 16:9`
  }

  const deckFault = (slides) => {
    if (slides.length === 0) return 'no slide'
    if ([...document.images].some((image) => !image.complete || image.naturalWidth === 0)) return LOAD_FAULT
    if ([...document.fonts].some((face) => face.status === 'error')) return 'a font does not load'
    return faults[0] || slides.map((slide, index) => slideFault(slide, index + 1)).find(Boolean) || null
  }

  const notRun = (reason) => ({ slides: 0, texts: 0, notRun: reason, defects: [] })

  const measure = (slides) => {
    const fault = deckFault(slides)
    if (fault) return notRun(fault)
    const textsBySlide = slides.map(textsOf)
    const texts = textsBySlide.reduce((sum, found) => sum + found.length, 0)
    if (texts === 0) return notRun('no text')
    const perSlide = slides.flatMap((slide, index) => {
      const number = index + 1
      const unit = LIMITS.slideWidth / slide.getBoundingClientRect().width
      const nodes = textNodesOf(slide)
      return [
        ...titleDefects(slide, number),
        ...sizeDefects(textsBySlide[index], unit, number),
        ...itemDefects(slide, number),
        ...outsideDefects(slide, nodes, unit, number),
        ...spillDefects(slide, unit, number),
        ...contrastDefects(nodes, number),
      ]
    })
    const defects = [
      ...perSlide,
      ...fontDefects(textsBySlide),
      ...accentDefects(slides),
      ...gradientDefects(slides),
      ...animationDefects(slides),
    ]
    return { slides: slides.length, texts, notRun: null, defects: defects.slice(0, LIMITS.reports) }
  }

  const finishAnimations = () => {
    for (const animation of document.getAnimations()) {
      if (Number.isFinite(animation.effect.getComputedTiming().endTime)) animation.finish()
    }
  }

  const reachEveryLayer = () => {
    const style = document.createElement('style')
    style.textContent = '*{pointer-events:auto !important}'
    document.head.append(style)
  }

  const show = (slide) => {
    scrollTo(0, 0)
    const box = slide.getBoundingClientRect()
    const root = document.documentElement
    root.style.overflow = 'hidden'
    root.style.transformOrigin = '0 0'
    root.style.transform = `scale(${LIMITS.slideWidth / box.width}) translate(${-box.left}px, ${-box.top}px)`
  }

  const write = (report) => {
    const bytes = new TextEncoder().encode(toJson(report))
    const node = document.createElement('pre')
    node.id = `fm-report-${nonce}`
    node.textContent = encode(Array.from(bytes, (byte) => String.fromCharCode(byte)).join(''))
    document.documentElement.append(node)
  }

  const run = () => {
    const slides = [...document.querySelectorAll('section.slide')]
    const image = /^#fm-slide=(\d+)$/.exec(location.hash)
    reach('fonts ready')
    if (image) {
      finishAnimations()
      show(slides[Number(image[1]) - 1])
      return
    }
    try {
      finishAnimations()
      reachEveryLayer()
      reach('measurement started')
      write(measure(slides))
    } catch (error) {
      write(notRun(`an error in the measurement: ${error.message}`))
    }
    reach('report written')
  }

  addEventListener('load', () => {
    reach('page loaded')
    document.fonts.ready.then(run)
  })
})()
