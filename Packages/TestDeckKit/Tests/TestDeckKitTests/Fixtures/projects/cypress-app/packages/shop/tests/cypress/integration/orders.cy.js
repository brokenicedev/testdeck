import orders from "../pages/orders"

before(() => {
    cy.migrateSeedDatabase();
})

describe('Orders', () => {
    beforeEach(() => {
        cy.viewport('macbook-16');
    })

    it('User can see index', () => {
        cy.loginAsAdmin();
        orders.visitIndex();
        cy.contains("No records found");
    });

    // it('commented out', () => {})

    context("with an order", () => {
        it(`can open the order`, () => {
            cy.php("\\App\\Models\\Order::factory()->create();");
        });

        it.skip('can delete the order', () => {});
    });

    it('User can create a new "order"', () => {
        const label = 'it("not a test")';
    });
});
