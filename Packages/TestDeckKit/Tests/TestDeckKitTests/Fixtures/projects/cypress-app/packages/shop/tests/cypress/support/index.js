Cypress.Commands.add("migrateSeedDatabase", () => cy.exec("php artisan migrate:fresh --seed"))
