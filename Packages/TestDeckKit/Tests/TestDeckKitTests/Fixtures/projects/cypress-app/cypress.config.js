const { defineConfig } = require('cypress')

module.exports = defineConfig({
    projectId: 'abc123',
    retries: 1,
    // video: true,
    videosFolder: 'tests/cypress/videos',
    screenshotsFolder: './tests/cypress/screenshots',
    e2e: {
        setupNodeEvents(on, config) {
            return require('./packages/shop/tests/cypress/plugins/index.js')(on, config)
        },
        baseUrl: 'http://127.0.0.1:8001',
        specPattern: 'packages/shop/tests/cypress/integration/**/*.cy.{js,jsx,ts,tsx}',
        supportFile: 'packages/shop/tests/cypress/support/index.js',
    },
    component: {
        specPattern: 'src/**/*.component.cy.js',
    },
})
