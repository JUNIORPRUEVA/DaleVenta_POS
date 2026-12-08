// class-validator usa Reflect.metadata al decorar el DTO; sin esta carga el
// archivo falla al importarse (Reflect.getMetadata is not a function).
import 'reflect-metadata';
import { plainToInstance } from 'class-transformer';
import { validateSync } from 'class-validator';
import { CreateSaleItemDto } from './create-sale.dto';

const baseItem = {
  productName: 'Manual',
  qty: 1,
  priceSoldUnit: 100,
  costUnitSnapshot: 0,
};

describe('manual fiscal classification input', () => {
  it.each(['PRODUCT', 'SERVICE', undefined])(
    'accepts %s and keeps older clients working',
    (manualItemType) => {
      const item = plainToInstance(CreateSaleItemDto, {
        ...baseItem,
        manualItemType,
      });
      expect(
        validateSync(item, { whitelist: true, forbidNonWhitelisted: true }),
      ).toEqual([]);
    },
  );

  it('rejects an unknown classification instead of treating it as Product', () => {
    const item = plainToInstance(CreateSaleItemDto, {
      ...baseItem,
      manualItemType: 'OTHER',
    });
    const errors = validateSync(item, {
      whitelist: true,
      forbidNonWhitelisted: true,
    });
    expect(errors.some((error) => error.property === 'manualItemType')).toBe(
      true,
    );
  });
});
